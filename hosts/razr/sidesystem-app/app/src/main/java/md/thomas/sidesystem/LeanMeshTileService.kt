package md.thomas.sidesystem

import android.app.PendingIntent
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch

class LeanMeshTileService : TileService() {

    private val serviceScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    override fun onStartListening() {
        super.onStartListening()
        refreshTile()
    }

    override fun onClick() {
        super.onClick()
        serviceScope.launch {
            val mesh = SideSystemCtl.fetchMeshStatus()
            if (!mesh.personalProvisioned && !mesh.palomaProvisioned) {
                openDashboard()
                return@launch
            }

            val tile = qsTile
            if (tile != null) {
                tile.label = "Lean-Mesh"
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    tile.subtitle = if (mesh.personalUp || mesh.palomaUp) {
                        "Disconnecting..."
                    } else {
                        "Connecting..."
                    }
                }
                tile.updateTile()
            }

            if (mesh.personalUp || mesh.palomaUp) {
                SideSystemCtl.meshDown()
            } else {
                SideSystemCtl.meshUp()
            }

            val updated = SideSystemCtl.fetchMeshStatus()
            applyTileState(updated)
        }
    }

    override fun onDestroy() {
        serviceScope.cancel()
        super.onDestroy()
    }

    private fun refreshTile() {
        serviceScope.launch {
            val mesh = SideSystemCtl.fetchMeshStatus()
            applyTileState(mesh)
        }
    }

    private fun applyTileState(mesh: LeanMeshStatus) {
        val tile = qsTile ?: return
        val connected = mesh.personalUp || mesh.palomaUp
        tile.label = "Lean-Mesh"
        tile.state = if (connected) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            tile.subtitle = when {
                mesh.personalUp -> "${mesh.personalIp} · Spark"
                mesh.palomaUp -> "${mesh.palomaIp} · Paloma"
                !mesh.personalProvisioned -> "Awaiting manifest"
                else -> "Disconnected"
            }
        }
        tile.updateTile()
    }

    private fun openDashboard() {
        val intent = Intent(this, MainActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            val pendingIntent = PendingIntent.getActivity(
                this,
                0,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            startActivityAndCollapse(pendingIntent)
        } else {
            @Suppress("DEPRECATION")
            startActivityAndCollapse(intent)
        }
    }

    companion object {
        fun requestTileUpdate(context: Context) {
            try {
                requestListeningState(
                    context.applicationContext,
                    ComponentName(context.applicationContext, LeanMeshTileService::class.java)
                )
            } catch (_: Exception) {
                // Ignore if tile is not pinned or SystemUI is unavailable
            }
        }
    }
}
