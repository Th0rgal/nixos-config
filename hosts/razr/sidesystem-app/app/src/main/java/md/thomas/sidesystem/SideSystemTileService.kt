package md.thomas.sidesystem

import android.content.ComponentName
import android.content.Context
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import java.util.Locale

class SideSystemTileService : TileService() {

    private val serviceScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    override fun onStartListening() {
        super.onStartListening()
        refreshTile()
    }

    override fun onClick() {
        super.onClick()
        serviceScope.launch {
            val current = SideSystemCtl.fetchStatus(this@SideSystemTileService)
            val tile = qsTile
            if (tile != null) {
                tile.label = "SideSystem"
                tile.state = Tile.STATE_UNAVAILABLE
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    tile.subtitle = if (current.containerRunning) "Stopping NixOS..." else "Starting minimal..."
                }
                tile.updateTile()
            }

            if (current.containerRunning) {
                SideSystemCtl.containerStop()
            } else {
                // Low-resources boot: minimal container only. The desktop and
                // on-demand services have their own controls in the app (and the
                // dedicated SideSystem Desktop tile).
                SideSystemCtl.containerStart()
            }

            val updated = SideSystemCtl.fetchStatus(this@SideSystemTileService)
            SideSystemStatusService.sync(this@SideSystemTileService, updated.containerRunning)
            applyTileState(updated)
            SideSystemDesktopTileService.requestTileUpdate(this@SideSystemTileService)
        }
    }

    override fun onDestroy() {
        serviceScope.cancel()
        super.onDestroy()
    }

    private fun refreshTile() {
        serviceScope.launch {
            val status = SideSystemCtl.fetchStatus(this@SideSystemTileService)
            SideSystemStatusService.sync(this@SideSystemTileService, status.containerRunning)
            applyTileState(status)
        }
    }

    private fun applyTileState(status: SideSystemStatus) {
        val tile = qsTile ?: return
        tile.label = "SideSystem"
        tile.state = when {
            !status.rootAvailable -> Tile.STATE_UNAVAILABLE
            status.containerRunning -> Tile.STATE_ACTIVE
            else -> Tile.STATE_INACTIVE
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            tile.subtitle = when {
                !status.rootAvailable -> "Root required"
                status.containerRunning && status.bonsaiPhase == "decoding" && status.bonsaiTokS > 0.05f ->
                    String.format(Locale.US, "NPU %.1f tok/s", status.bonsaiTokS)
                status.containerRunning && status.bonsaiPhase == "prefill" ->
                    "NPU prefill"
                status.containerRunning && status.desktopRunning ->
                    "NixOS · Hyprland"
                status.containerRunning && status.bonsaiRunning ->
                    "NixOS · NPU ready"
                status.containerRunning && status.servicesRunning ->
                    "NixOS · Services"
                status.containerRunning ->
                    "NixOS · Minimal"
                else ->
                    "Stopped"
            }
        }
        tile.updateTile()
    }

    companion object {
        fun requestTileUpdate(context: Context) {
            try {
                requestListeningState(
                    context.applicationContext,
                    ComponentName(context.applicationContext, SideSystemTileService::class.java)
                )
            } catch (_: Exception) {
                // Ignore if tile is not pinned or SystemUI is unavailable
            }
        }
    }
}
