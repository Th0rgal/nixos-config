#!/system/bin/sh
# On-demand Local NPU backend launcher for Motorola Razr 60 Ultra (:8092).
# Invoked by `sidesystem-bridged` (`BONSAI_START [npu|vulkan]`) from `bonsai-proxy` (:8090).
# Runs Qwen4-35B-A3B + Engram 20B (56.38B) on Tri-Engine v2 (Hexagon V79 HMX + Adreno 830 + Oryon),
# with automatic RAM-aware layer split and safe_run.sh anti-OOM watchdog.
set -eu

ACTION="${1:-status}"
LOG="/data/local/tmp/bonsai-shootout/llama-server.log"

TRI_DIR="/data/local/tmp/bonsai-shootout/qwen4-tri-v2"
QWEN4_COMPACT_MODEL="/data/local/tmp/bonsai-shootout/models/qwen4-hmx/Qwen4-35B-A3B-Full40-HMX-Compact-00001-of-00002.gguf"
QWEN4_IQ2_MODEL="/data/local/tmp/bonsai-shootout/models/qwen4-hmx/Qwen4-35B-A3B-Full40-HMX-IQ2XXS-00001-of-00002.gguf"
# Default to Full40-HMX-Compact (8.895 GiB) so 32-36 layers fit directly on HTP0+Vulkan0
# within 16 GB RAM (fast 15-53 tok/s prefill even folded at 1.01 GHz + 2.5 GiB free RAM margin).
# Set QWEN4_PREFER_IQ2=1 to force the 10.07 GiB Full40-HMX-IQ2XXS shard when unfolded.
if [ "${QWEN4_PREFER_IQ2:-0}" = "1" ] && [ -f "$QWEN4_IQ2_MODEL" ]; then
  QWEN4_MODEL="$QWEN4_IQ2_MODEL"
elif [ -f "$QWEN4_COMPACT_MODEL" ]; then
  QWEN4_MODEL="$QWEN4_COMPACT_MODEL"
else
  QWEN4_MODEL="$QWEN4_IQ2_MODEL"
fi
QWEN4_CACHE="/data/local/nixos/mnt/home/thomas/bonsai-shootout/prompt-cache-qwen4-v2"

is_running() {
  pidof llama-server llama-server-npu >/dev/null 2>&1
}

case "$ACTION" in
  stop)
    killall llama-server llama-server-npu 2>/dev/null || true
    echo "OK stopped"
    ;;
  status)
    if is_running; then echo "OK running"; else echo "OK stopped"; fi
    ;;
  start)
    if is_running; then echo "OK already_running"; exit 0; fi

    if [ ! -x "$TRI_DIR/bin/llama-server" ] || [ ! -f "$QWEN4_MODEL" ]; then
      echo "ERR Qwen4 Tri-Engine v2 bundle or model missing at $QWEN4_MODEL" >&2
      exit 1
    fi

    mkdir -p "$QWEN4_CACHE"
    # Unlock Adreno 830 DVFS ceiling (0 = 1.10 GHz) while NPU+Vulkan0 server is active
    # so Vulkan0 MoE prefills never hit KGSL 2s TDR when SideSystem returns to eco profile.
    printf '0\n' > /sys/class/kgsl/kgsl-3d0/max_pwrlevel 2>/dev/null || true
    AVAIL_KB="$(awk '/MemAvailable:/ {print $2}' /proc/meminfo 2>/dev/null || echo 8500000)"
    if [ "$QWEN4_MODEL" = "$QWEN4_IQ2_MODEL" ]; then
      if [ "$AVAIL_KB" -ge 9200000 ]; then
        OT_SPEC="per_layer_tok_embd=CPU,blk\.[0-9]\.ffn_.*_exps=CPU,blk\.1[0-5]\.ffn_.*_exps=Vulkan0"
      else
        OT_SPEC="per_layer_tok_embd=CPU,blk\.([0-9]|1[0-5])\.ffn_.*_exps=CPU,blk\.1[6-9]\.ffn_.*_exps=Vulkan0"
      fi
    elif [ "$AVAIL_KB" -ge 8200000 ]; then
      OT_SPEC="per_layer_tok_embd=CPU,blk\.[0-3]\.ffn_.*_exps=CPU,blk\.2[4-9]\.ffn_.*_exps=Vulkan0"
    else
      OT_SPEC="per_layer_tok_embd=CPU,blk\.([0-9]|1[01])\.ffn_.*_exps=CPU,blk\.2[4-9]\.ffn_.*_exps=Vulkan0"
    fi

    export LD_LIBRARY_PATH="$TRI_DIR/lib"
    export ADSP_LIBRARY_PATH="$TRI_DIR/lib;/vendor/lib/rfsa/adsp;/vendor/dsp/cdsp;/system/lib/rfsa/adsp"
    export GGML_HEXAGON_DEVICES="HTP0"
    export GGML_HEXAGON_POWER_MODE="burst"
    export GGML_HEXAGON_MM_SELECT="3"
    export GGML_HEXAGON_FA_SELECT="3"
    export LLAMA_MMAP_RANDOM="0"
    export LLAMA_SCHED_ASYNC_OVERLAP="1"
    export MIN_AVAIL_KB="${MIN_AVAIL_KB:-750000}"

    # Keep -b/-ub at 128 so multi-hundred-token Vulkan0 IQ2_XXS prefills never hit Android KGSL TDR (~2s).
    nohup "$TRI_DIR/safe_run.sh" "$TRI_DIR/bin/llama-server" \
      -m "$QWEN4_MODEL" \
      -a qwen4-35b-a3b-tri \
      --host 127.0.0.1 --port 8092 \
      -dev HTP0,Vulkan0 -ts 100/0 -ngl 99 -t 6 -c 8192 -np 1 -cram 0 -b 128 -ub 128 \
      --ctx-checkpoints 4 --slot-save-path "$QWEN4_CACHE" \
      -fa on -ctk q8_0 -ctv q8_0 \
      --no-repack -lm mmap --fit off \
      -ot "$OT_SPEC" \
      --reasoning off \
      --no-reasoning-preserve \
      --jinja --metrics >"$LOG" 2>&1 </dev/null &
    echo "OK started"
    ;;
esac
