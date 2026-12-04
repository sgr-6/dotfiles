// Dock for Hyprland (replaces nwg-dock-hyprland). Icons only, no background,
// floats over windows, shown/hidden with Ctrl+Alt+D (scripts/Dock.sh).
//   click app in front      -> minimize it (moved to the hidden "minimized" workspace)
//   click minimized app     -> bring it back here and focus it
//   click other running app -> focus it
//   click app not running   -> open it
//   middle click            -> open a new window
//   right click             -> pin / unpin
// Pinned apps are shared with nwg-dock: ~/.cache/nwg-dock-pinned
// Start: qs -c dock -n      Toggle: qs -c dock ipc call dock toggle
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Hyprland
import QtQuick
import QtQuick.Layouts

ShellRoot {
    id: root
    property bool shown: false
    readonly property int iconSize: 40
    readonly property string minWs: "special:minimized"

    IpcHandler {
        target: "dock"
        function toggle(): void { root.shown = !root.shown; }
        function open(): void { root.shown = true; }
        function close(): void { root.shown = false; }
        // Same as clicking that app's icon (handy for testing or key binds).
        function activate(appId: string): void { root.activate(appId); }
    }

    // ---------- pinned apps (same file nwg-dock used) ----------
    FileView {
        id: pinFile
        path: Quickshell.env("HOME") + "/.cache/nwg-dock-pinned"
        watchChanges: true
        onFileChanged: reload()
        printErrors: false
    }
    readonly property var pinned: (pinFile.text() || "").split("\n")
        .map(s => s.trim()).filter(s => s.length > 0)

    function togglePin(appId) {
        const list = pinned.slice();
        const i = list.indexOf(appId);
        if (i >= 0) list.splice(i, 1); else list.push(appId);
        pinFile.setText(list.join("\n") + "\n");
    }

    // ---------- windows ----------
    function appIdOf(t) {
        if (t.wayland && t.wayland.appId) return t.wayland.appId;
        if (t.lastIpcObject && t.lastIpcObject.class) return t.lastIpcObject.class;
        return "";
    }
    function addr(t) {
        const a = String(t.address || "");
        return a.startsWith("0x") ? a : "0x" + a;
    }
    // The window in front. Ask the windows themselves first: Hyprland's own
    // "active window" is only known after the next focus change.
    function activeTl() {
        const list = Hyprland.toplevels.values;
        for (let i = 0; i < list.length; i++)
            if (list[i].wayland && list[i].wayland.activated) return list[i];
        return Hyprland.activeToplevel;
    }
    function currentWs() {
        if (Hyprland.focusedWorkspace) return Hyprland.focusedWorkspace;
        if (Hyprland.focusedMonitor && Hyprland.focusedMonitor.activeWorkspace) return Hyprland.focusedMonitor.activeWorkspace;
        return null;
    }
    Component.onCompleted: {
        Hyprland.refreshMonitors();
        Hyprland.refreshWorkspaces();
        Hyprland.refreshToplevels();
    }
    function isMinimized(t) {
        return t.workspace !== null && t.workspace.name === root.minWs;
    }
    function windowsOf(appId) {
        const out = [];
        const list = Hyprland.toplevels.values;
        for (let i = 0; i < list.length; i++)
            if (appIdOf(list[i]) === appId) out.push(list[i]);
        return out;
    }
    // Pinned apps first (in order), then running apps that are not pinned.
    readonly property var apps: {
        const seen = {}, out = [];
        for (const id of pinned) { if (!seen[id]) { seen[id] = true; out.push(id); } }
        const list = Hyprland.toplevels.values;
        for (let i = 0; i < list.length; i++) {
            const id = appIdOf(list[i]);
            if (id && id !== "kitty-dropterm" && !seen[id]) { seen[id] = true; out.push(id); }
        }
        return out;
    }

    // Hyprland 0.57 Lua dispatchers (the classic "movetoworkspacesilent" via
    // exec_raw is accepted but does nothing for other windows).
    function moveWin(t, ws) {
        const w = typeof ws === "number" ? String(ws) : '"' + ws + '"';
        Hyprland.dispatch('hl.dsp.window.move({ workspace = ' + w + ', follow = false, window = "address:' + addr(t) + '" })');
    }
    function focusWin(t) {
        Hyprland.dispatch('hl.dsp.focus({ window = "address:' + addr(t) + '" })');
    }
    function entryFor(appId) {
        return DesktopEntries.byId(appId) || DesktopEntries.heuristicLookup(appId);
    }
    function launch(appId) {
        const e = entryFor(appId);
        if (e) e.execute();
        else Quickshell.execDetached(["sh", "-c", appId]);
    }

    function activate(appId) {
        const wins = windowsOf(appId);
        if (wins.length === 0) { launch(appId); return; }
        const active = activeTl();
        const here = currentWs();

        // In front already -> minimize it.
        if (active && appIdOf(active) === appId && !isMinimized(active)) {
            moveWin(active, root.minWs);
            return;
        }
        // Minimized -> bring back to this workspace and focus it.
        for (const w of wins) {
            if (isMinimized(w)) {
                moveWin(w, here ? here.id : 1);
                focusWin(w);
                return;
            }
        }
        // Otherwise focus its window (prefer one on this workspace).
        let pick = wins[0];
        for (const w of wins) if (here && w.workspace && w.workspace.id === here.id) { pick = w; break; }
        focusWin(pick);
    }

    // ---------- dock window ----------
    PanelWindow {
        id: dock
        visible: root.shown
        anchors { bottom: true }
        margins { bottom: 10 }
        exclusionMode: ExclusionMode.Ignore
        exclusiveZone: 0
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.namespace: "qs-dock"
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
        implicitWidth: row.implicitWidth + 16
        implicitHeight: root.iconSize + 22
        color: "transparent"

        RowLayout {
            id: row
            anchors.centerIn: parent
            spacing: 6

            Repeater {
                model: root.apps
                delegate: Item {
                    id: cell
                    required property string modelData
                    // Re-look-up once the app list has loaded (it loads in the background).
                    readonly property var entry: { DesktopEntries.applications.values; return root.entryFor(modelData); }
                    readonly property var wins: root.windowsOf(modelData)
                    readonly property bool running: wins.length > 0
                    readonly property var front: root.activeTl()
                    readonly property bool focused: front !== null && front !== undefined
                        && root.appIdOf(front) === modelData && !root.isMinimized(front)
                    readonly property bool allMinimized: running && wins.every(w => root.isMinimized(w))

                    implicitWidth: root.iconSize + 10
                    implicitHeight: root.iconSize + 18

                    Rectangle {
                        anchors.fill: parent
                        anchors.bottomMargin: 8
                        radius: 8
                        color: ma.containsMouse ? Qt.rgba(1, 1, 1, 0.18) : "transparent"
                    }
                    Image {
                        id: icon
                        anchors.horizontalCenter: parent.horizontalCenter
                        y: 5
                        width: root.iconSize; height: root.iconSize
                        sourceSize.width: root.iconSize * 2
                        sourceSize.height: root.iconSize * 2
                        smooth: true
                        opacity: cell.allMinimized ? 0.55 : 1
                        // Try the icon theme, then the usual icon folders directly
                        // (Qt does not see ~/.local/share/icons/hicolor), then a generic icon.
                        readonly property var candidates: {
                            const name = cell.entry && cell.entry.icon ? cell.entry.icon : cell.modelData;
                            const home = Quickshell.env("HOME");
                            const list = [];
                            if (name.startsWith("/")) list.push("file://" + name);
                            list.push(Quickshell.iconPath(name, true));
                            list.push(Quickshell.iconPath(cell.modelData.toLowerCase(), true));
                            for (const base of [home + "/.local/share/icons/hicolor", "/usr/share/icons/hicolor"])
                                for (const size of ["256x256", "128x128", "scalable", "48x48"])
                                    list.push("file://" + base + "/" + size + "/apps/" + name + (size === "scalable" ? ".svg" : ".png"));
                            list.push("file:///usr/share/pixmaps/" + name + ".png");
                            list.push(Quickshell.iconPath("application-x-executable"));
                            return list.filter(x => x && x !== "file://");
                        }
                        property int tryIndex: 0
                        onCandidatesChanged: tryIndex = 0
                        source: candidates[Math.min(tryIndex, candidates.length - 1)]
                        // Step to the next candidate after this change finishes (no binding loop).
                        onStatusChanged: if (status === Image.Error && tryIndex < candidates.length - 1)
                            Qt.callLater(() => { icon.tryIndex = Math.min(icon.tryIndex + 1, icon.candidates.length - 1); })
                    }
                    // Running: short line. In front: longer line. Minimized: dot.
                    Rectangle {
                        visible: cell.running
                        anchors.horizontalCenter: parent.horizontalCenter
                        anchors.bottom: parent.bottom
                        anchors.bottomMargin: 3
                        height: 3; radius: 2
                        width: cell.allMinimized ? 4 : (cell.focused ? 18 : 8)
                        color: "white"
                        Behavior on width { NumberAnimation { duration: 120 } }
                    }
                    MouseArea {
                        id: ma
                        anchors.fill: parent
                        hoverEnabled: true
                        acceptedButtons: Qt.LeftButton | Qt.MiddleButton | Qt.RightButton
                        cursorShape: Qt.PointingHandCursor
                        onClicked: m => {
                            if (m.button === Qt.LeftButton) root.activate(cell.modelData);
                            else if (m.button === Qt.MiddleButton) root.launch(cell.modelData);
                            else root.togglePin(cell.modelData);
                        }
                    }
                }
            }

            // App launcher
            Item {
                implicitWidth: root.iconSize + 10
                implicitHeight: root.iconSize + 18
                Rectangle {
                    anchors.fill: parent
                    anchors.bottomMargin: 8
                    radius: 8
                    color: lma.containsMouse ? Qt.rgba(1, 1, 1, 0.18) : "transparent"
                }
                Text {
                    anchors.horizontalCenter: parent.horizontalCenter
                    y: 5
                    height: root.iconSize
                    verticalAlignment: Text.AlignVCenter
                    text: "󰀻"
                    color: "white"
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: root.iconSize - 8
                }
                MouseArea {
                    id: lma
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: Quickshell.execDetached([Quickshell.env("HOME") + "/.config/hypr/scripts/RofiLauncher.sh"])
                }
            }
        }
    }
}
