package com.sidescreen.app

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.provider.Settings
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.EditText
import android.widget.TextView
import com.google.android.material.dialog.MaterialAlertDialogBuilder

/**
 * The Wireless tab: the saved Macs, and the cards for pairing, connecting,
 * being connected and a failed attempt.
 *
 * A saved Mac leaves the list only when the user deletes it. The list stays on
 * screen next to the error and camera-permission cards, so neither a Mac that
 * is switched off nor a blocked camera keeps the user from connecting.
 */
class WirelessTabController(
    private val activity: Activity,
    private val views: Views,
    private val storage: PairedHostStorage,
    private val cameraPerm: CameraPermissionManager,
    private val onConnectRequested: (mac: SavedMac, deviceName: String) -> Unit,
    /** Code pairing (issue #35): open the "enter code" dialog, filled in for a Mac that needs pairing again. */
    private val onCodePairRequested: (prefill: SavedMac?) -> Unit,
    /** Stop connecting, or stop waiting for a dropped connection to come back. */
    private val onCancelRequested: () -> Unit,
) {
    data class Views(
        val connecting: View,
        val firstTime: View,
        val connected: View,
        val savedMacs: View,
        val savedMacsList: ViewGroup,
        val repair: View,
        val permDenied: View,
        val scanButton: Button,
        val rescanButton: Button,
        val addScanButton: Button,
        val enterCodeButton: Button,
        val repairEnterCodeButton: Button,
        val permDeniedEnterCodeButton: Button,
        val addEnterCodeButton: Button,
        val retryButton: Button,
        val cancelButton: Button,
        val openSettingsButton: Button,
        val connectedMacName: TextView,
        val connectedMacIp: TextView,
        val connectingLabel: TextView,
        val connectingSubtitle: TextView,
        val repairTitle: TextView,
        val repairMessage: TextView,
    )

    enum class State { FIRST_TIME, CONNECTING, CONNECTED, SAVED_MACS, REPAIR_NEEDED, PERM_DENIED }

    private var state: State = State.FIRST_TIME

    /**
     * The Mac being connected to, or the last one tried. One from a fresh QR is
     * only here until it accepts the tablet: a scan that leads nowhere must not
     * replace a pairing that works.
     */
    private var current: SavedMac? = null

    fun bind() {
        views.scanButton.setOnClickListener { triggerScan() }
        views.rescanButton.setOnClickListener { triggerScan() }
        views.addScanButton.setOnClickListener { triggerScan() }
        views.enterCodeButton.setOnClickListener { onCodePairRequested(null) }
        views.permDeniedEnterCodeButton.setOnClickListener { onCodePairRequested(null) }
        views.addEnterCodeButton.setOnClickListener { onCodePairRequested(null) }
        views.repairEnterCodeButton.setOnClickListener { onCodePairRequested(current) }
        views.openSettingsButton.setOnClickListener { cameraPerm.openAppSettings() }
        views.cancelButton.setOnClickListener { onCancelRequested() }
        views.retryButton.setOnClickListener { current?.let { connectTo(it) } ?: show() }
    }

    /** The TCP stream went down (Disconnect, network drop, and so on). */
    fun onStreamDisconnected() {
        android.util.Log.i("WirelessTabController", "onStreamDisconnected called, current state=$state")
        show()
    }

    private fun transition(next: State) {
        android.util.Log.i("WirelessTabController", "transition $state → $next")
        state = next
        val macs = storage.all()
        val listed = next == State.SAVED_MACS || next == State.REPAIR_NEEDED || next == State.PERM_DENIED
        renderSavedMacs(macs)
        views.connecting.visibility = if (next == State.CONNECTING) View.VISIBLE else View.GONE
        views.firstTime.visibility = if (next == State.FIRST_TIME) View.VISIBLE else View.GONE
        views.connected.visibility = if (next == State.CONNECTED) View.VISIBLE else View.GONE
        views.savedMacs.visibility = if (listed && macs.isNotEmpty()) View.VISIBLE else View.GONE
        views.repair.visibility = if (next == State.REPAIR_NEEDED) View.VISIBLE else View.GONE
        views.permDenied.visibility = if (next == State.PERM_DENIED) View.VISIBLE else View.GONE
    }

    private fun renderSavedMacs(macs: List<SavedMac>) {
        views.savedMacsList.removeAllViews()
        for (mac in macs) {
            val row = activity.layoutInflater.inflate(R.layout.item_saved_mac, views.savedMacsList, false)
            row.findViewById<TextView>(R.id.savedMacName).text = mac.displayName
            row.findViewById<TextView>(R.id.savedMacAddress).text = mac.addressLabel
            row.findViewById<Button>(R.id.savedMacConnect).setOnClickListener { connectTo(mac) }
            row.findViewById<Button>(R.id.savedMacRename).setOnClickListener {
                askName("Rename Mac", mac.displayName) { name ->
                    if (name != null) {
                        storage.rename(mac.id, name)
                        transition(state)
                    }
                }
            }
            row.findViewById<Button>(R.id.savedMacDelete).setOnClickListener { confirmDelete(mac) }
            views.savedMacsList.addView(row)
        }
    }

    private fun confirmDelete(mac: SavedMac) {
        MaterialAlertDialogBuilder(activity)
            .setTitle("Delete ${mac.displayName}?")
            .setMessage(
                "This tablet will have to be paired again before it can connect to this Mac over Wi-Fi.\n\n" +
                    "If the tablet is this Mac's only screen, make sure you can still connect by USB.",
            )
            .setPositiveButton("Delete") { _, _ ->
                storage.remove(mac.id)
                // Or "Try again" would bring the deleted Mac back.
                if (current?.id == mac.id) current = null
                show()
            }
            .setNegativeButton("Cancel", null)
            .show()
    }

    /** Asks for a Mac's name; [onDone] gets null when the user cancels or leaves it empty. */
    private fun askName(
        title: String,
        prefill: String,
        onDone: (String?) -> Unit,
    ) {
        val view = activity.layoutInflater.inflate(R.layout.dialog_mac_name, null)
        val field = view.findViewById<EditText>(R.id.macNameField)
        field.setText(prefill)
        field.setSelection(field.text.length)
        var name: String? = null
        MaterialAlertDialogBuilder(activity)
            .setTitle(title)
            .setView(view)
            .setPositiveButton("Save") { _, _ -> name = field.text.toString().trim().ifBlank { null } }
            .setNegativeButton("Cancel", null)
            .setOnDismissListener { if (!activity.isFinishing && !activity.isDestroyed) onDone(name) }
            .show()
    }

    /**
     * Called when the Wireless tab becomes visible.
     *
     * No auto-connect: even when a Mac is saved, the user must press Connect to
     * actually start a connection. Auto-connect was confusing because it could
     * run silently while the user toggled tabs.
     */
    fun show() {
        when {
            storage.all().isNotEmpty() -> transition(State.SAVED_MACS)
            cameraPerm.isPermanentlyDenied() -> transition(State.PERM_DENIED)
            else -> transition(State.FIRST_TIME)
        }
    }

    fun onScanResult(url: String) {
        val parsed = PairingURL.parse(url) ?: return
        val mac =
            SavedMac(
                macName = parsed.macName,
                host = parsed.host,
                port = parsed.port,
                tokenB64 = SavedMac.encodeToken(parsed.token),
                altHosts = parsed.altHosts,
                encrypts = parsed.encrypts,
            )
        nameThenConnect(mac)
    }

    /**
     * Code pairing succeeded (issue #35): the Mac issued the real token. It is
     * saved right away, because the code that bought it cannot be used twice.
     */
    fun onCodePairComplete(
        host: String,
        port: Int,
        token: ByteArray,
        macName: String,
        encrypted: Boolean,
    ) {
        val mac = SavedMac(macName, host, port, SavedMac.encodeToken(token), encrypts = encrypted)
        nameThenConnect(storage.add(mac))
    }

    private fun nameThenConnect(mac: SavedMac) {
        if (!mac.needsName) {
            connectTo(mac)
            return
        }
        askName("Name this Mac", "") { name ->
            if (name != null) storage.rename(mac.id, name)
            connectTo(if (name == null) mac else mac.copy(label = name))
        }
    }

    private fun connectTo(mac: SavedMac) {
        // The list may hold a newer version, renamed since the last attempt.
        val latest = storage.all().firstOrNull { it.id == mac.id } ?: mac
        current = latest
        showConnecting("Connecting to ${latest.displayName}", latest.addressLabel)
        onConnectRequested(latest, defaultDeviceName(activity))
    }

    /** A Mac saved with this address has encrypted before. */
    fun hasEncrypted(host: String): Boolean = storage.all().any { it.encrypts && host in it.addresses }

    /** The Mac whose connection dropped, as it is saved now; null when there is nothing to go back to. */
    fun reconnectTarget(): SavedMac? = current?.let { mac -> storage.all().firstOrNull { it.id == mac.id } }

    val currentName: String
        get() = current?.displayName ?: SavedMac.FALLBACK_NAME

    fun showReconnecting() {
        showConnecting("Reconnecting to $currentName", "The connection dropped. This goes on until the Mac answers.")
    }

    fun showSwitching(toCable: Boolean) {
        if (toCable) {
            showConnecting("Switching to USB", "The cable is plugged in.")
        } else {
            showConnecting("Switching to wireless", "The cable was unplugged.")
        }
    }

    fun onConnectError(error: StreamClient.WirelessConnectError) {
        val name = current?.displayName ?: "your Mac"
        val canRetry = error.mayPass
        views.retryButton.visibility = if (canRetry) View.VISIBLE else View.GONE
        when (error) {
            is StreamClient.WirelessConnectError.NetworkUnreachable -> {
                views.repairTitle.text = "⚠ Couldn't reach $name"
                views.repairMessage.text =
                    "No response" + (current?.let { " at ${it.addressLabel}" } ?: "") + ".\n\n" +
                    "Check that the Mac is on, Main Screen is running, and both devices are on the same " +
                    "Wi-Fi or VPN. If the Mac's address or port changed, scan its QR code again."
            }
            is StreamClient.WirelessConnectError.TokenRejected -> {
                views.repairTitle.text = "⚠ Pair again"
                views.repairMessage.text =
                    "$name no longer accepts this pairing (e.g. Reset Token clicked, or reinstalled). " +
                    "Scan the new QR code to pair again."
            }
            is StreamClient.WirelessConnectError.ProtocolError -> {
                views.repairTitle.text = "⚠ Connection error"
                views.repairMessage.text =
                    "Couldn't complete the secure handshake with $name. Try again, or scan the QR code again."
            }
            is StreamClient.WirelessConnectError.NotEncrypted -> {
                views.repairTitle.text = "⚠ Not encrypted"
                views.repairMessage.text =
                    "$name encrypted the connection before, but not now. Update the app on the Mac."
            }
        }
        transition(State.REPAIR_NEEDED)
    }

    private fun showConnecting(
        title: String,
        subtitle: String,
    ) {
        views.connectingLabel.text = title
        views.connectingSubtitle.text = subtitle
        transition(State.CONNECTING)
    }

    /**
     * The Mac accepted the tablet, so what was used to get there is worth saving.
     *
     * @param ip the address that answered, which is the VPN one away from home.
     * @param encrypted remembered, so that it cannot be switched off unnoticed later
     */
    fun onConnectSuccess(
        ip: String?,
        encrypted: Boolean,
    ) {
        val mac = current?.let { storage.add(it.copy(encrypts = it.encrypts || encrypted)) }
        current = mac
        views.connectedMacName.text = mac?.displayName ?: SavedMac.FALLBACK_NAME
        views.connectedMacIp.text = ip ?: mac?.host ?: "—"
        transition(State.CONNECTED)
    }

    fun onCameraPermissionResult(granted: Boolean) {
        if (granted) {
            // Re-evaluate; user just granted, jump straight into scanner.
            launchScanner()
        } else if (cameraPerm.isPermanentlyDenied()) {
            transition(State.PERM_DENIED)
        }
        // else: stay in current state; user can tap Scan again to re-prompt.
    }

    private fun triggerScan() {
        if (cameraPerm.isPermanentlyDenied()) {
            transition(State.PERM_DENIED)
            return
        }
        if (!cameraPerm.isGranted()) {
            cameraPerm.request(REQ_CAMERA)
            return
        }
        launchScanner()
    }

    private fun launchScanner() {
        val intent = Intent(activity, QRScannerActivity::class.java)
        activity.startActivityForResult(intent, REQ_SCAN)
    }

    companion object {
        const val REQ_SCAN = 1001
        const val REQ_CAMERA = 1002

        /**
         * The device name sent in handshakes and in the identity message: the
         * name the user sees for their own device (Settings → About, Bluetooth —
         * "V50S ThinQ", "Galaxy Tab S9", or whatever they renamed it to), falling
         * back to the model code. The wire format caps the name at 64 UTF-8 BYTES
         * (not chars — a char-truncated non-ASCII name can still overflow and
         * fail the codec's require), and every source can legally be blank.
         */
        fun defaultDeviceName(context: Context): String {
            val resolver = context.contentResolver
            val candidates =
                sequence {
                    yield(runCatching { Settings.Global.getString(resolver, Settings.Global.DEVICE_NAME) }.getOrNull())
                    yield(runCatching { Settings.Secure.getString(resolver, "bluetooth_name") }.getOrNull())
                    yield(android.os.Build.MODEL)
                }
            var name = candidates.firstOrNull { !it.isNullOrBlank() }?.trim() ?: "Android"
            while (name.toByteArray(Charsets.UTF_8).size > 64) {
                name = name.dropLast(1)
            }
            return name
        }
    }
}
