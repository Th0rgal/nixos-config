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

/**
 * Quick Settings tile for the Hyprland desktop only.
 *
 * The main SideSystem tile boots the low-resources container (no desktop, no
 * on-demand services). This tile starts/stops the desktop on top of it;
 * starting the desktop also brings up the on-demand services target inside
 * the container (handled by `sidesystem-ctl desktop start`).
 */
class SideSystemDesktopTileService : TileService() {

    private val serviceScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    override fun onStartListening() {
        super.onStartListening()
        refreshTile()
    }

    override fun onClick() {
        super.onClick()
        serviceScope.launch {
            val current = SideSystemCtl.fetchStatus(this@SideSystemDesktopTileService)
            val tile = qsTile
            if (tile != null) {
                tile.label = "SideSystem Desktop"
                tile.state = Tile.STATE_UNAVAILABLE
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    tile.subtitle = if (current.desktopRunning) "Stopping desktop..." else "Starting desktop..."
                }
                tile.updateTile()
            }

            if (current.desktopRunning) {
                SideSystemCtl.desktopStop()
            } else {
                SideSystemCtl.desktopStart()
            }

            val updated = SideSystemCtl.fetchStatus(this@SideSystemDesktopTileService)
            applyTileState(updated)
            SideSystemTileService.requestTileUpdate(this@SideSystemDesktopTileService)
        }
    }

    override fun onDestroy() {
        serviceScope.cancel()
        super.onDestroy()
    }

    private fun refreshTile() {
        serviceScope.launch {
            val status = SideSystemCtl.fetchStatus(this@SideSystemDesktopTileService)
            applyTileState(status)
        }
    }

    private fun applyTileState(status: SideSystemStatus) {
        val tile = qsTile ?: return
        tile.label = "SideSystem Desktop"
        tile.state = when {
            !status.rootAvailable || !status.containerRunning -> Tile.STATE_UNAVAILABLE
            status.desktopRunning -> Tile.STATE_ACTIVE
            else -> Tile.STATE_INACTIVE
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            tile.subtitle = when {
                !status.rootAvailable -> "Root required"
                !status.containerRunning -> "SideSystem stopped"
                status.desktopRunning -> "Hyprland running"
                else -> "Desktop off"
            }
        }
        tile.updateTile()
    }

    companion object {
        fun requestTileUpdate(context: Context) {
            try {
                requestListeningState(
                    context.applicationContext,
                    ComponentName(context.applicationContext, SideSystemDesktopTileService::class.java)
                )
            } catch (_: Exception) {
                // Ignore if tile is not pinned or SystemUI is unavailable
            }
        }
    }
}
