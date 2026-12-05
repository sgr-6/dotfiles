// Music on the Hyprland bar, modelled on GNOME's "Now Playing Card" extension.
//  - Bar widget: a ribbon visualiser (three see-through layers that swell with
//    the music, drawn per pixel at 60 fps) and the song title, which slides
//    smoothly when it is too long: pause, walk to the end, pause, return.
//    It sits on top of an empty Waybar slot (custom/nowplaying).
//  - Card: cover art, seek bar and controls, dropping down under the widget.
// Start: qs -c musiccard -n            (Hyprland starts it from user_startup.lua)
// Card:  qs -c musiccard ipc call card toggle <x>
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Hyprland
import Quickshell.Services.Mpris
import QtQuick
import QtQuick.Layouts

ShellRoot {
    id: root
    property bool shown: false
    property int cardX: 13
    readonly property string mono: "JetBrainsMono Nerd Font"

    // Where the Waybar slot is. Measured from Waybar's own layer (see barGeo
    // below), so the widget stays on the slot when the bar's size changes:
    // inside the left box's 1 px border, after its 4 px padding (Waybar CSS
    // .modules-left), full box height. These are only the first guess.
    property int slotX: 13
    property int slotY: 4
    property int slotH: 24
    // widths from Waybar CSS: #custom-nowplaying min-width 230, .idle 68
    readonly property int slotW: 230
    readonly property int idleW: 68

    Process {
        id: barGeo
        command: ["sh", "-c", "hyprctl -j monitors; echo @@; hyprctl -j layers"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const parts = text.split("@@");
                    const mons = JSON.parse(parts[0]), layers = JSON.parse(parts[1]);
                    const want = barWin.screen ? barWin.screen.name : "";
                    for (const mon of mons) {
                        if (want && mon.name !== want) continue;
                        const levels = layers[mon.name] ? layers[mon.name].levels : {};
                        for (const lvl in levels) for (const l of levels[lvl]) {
                            if (l.namespace !== "waybar" || l.h < 10 || l.h > 80 || l.y - mon.y > 40) continue;
                            root.slotX = l.x - mon.x + 1 + 4;
                            root.slotY = l.y - mon.y + 1;
                            root.slotH = l.h - 2;
                            return;
                        }
                    }
                } catch (e) {}
            }
        }
    }
    // Measure on start and whenever Waybar (re)opens or the monitors change;
    // the short wait lets Waybar finish sizing itself first.
    Timer { id: remeasure; interval: 400; onTriggered: barGeo.running = true }
    Connections {
        target: Hyprland
        function onRawEvent(event) {
            const n = event.name;
            if (((n === "openlayer" || n === "closelayer") && event.data === "waybar")
                || n === "monitoradded" || n === "monitorremoved") remeasure.restart();
        }
    }
    Component.onCompleted: remeasure.restart()

    // Playing player first, otherwise the first one with a title.
    readonly property MprisPlayer player: {
        const list = Mpris.players.values;
        let best = null;
        for (let i = 0; i < list.length; i++) {
            const p = list[i];
            if (!p.trackTitle) continue;
            if (p.isPlaying) return p;
            if (!best) best = p;
        }
        return best;
    }
    readonly property bool playing: player !== null && player.isPlaying
    readonly property bool fullscreen: Hyprland.focusedWorkspace !== null
                                       && Hyprland.focusedWorkspace.hasFullscreen

    function fmt(s) {
        if (!isFinite(s) || s < 0) s = 0;
        s = Math.floor(s);
        const m = Math.floor(s / 60), r = s % 60;
        return m + ":" + (r < 10 ? "0" : "") + r;
    }

    // ---------- spectrum from cava (only while playing) ----------
    readonly property int columns: 20
    property var levels: new Array(columns).fill(0)   // latest from cava, 0..1
    property var eased: new Array(columns).fill(0)    // eased values that get drawn

    Process {
        id: cava
        running: root.playing
        command: ["cava", "-p", Qt.resolvedUrl("cava.conf").toString().replace("file://", "")]
        stdout: SplitParser {
            onRead: data => {
                const parts = data.split(";");
                const out = [];
                for (let i = 0; i < parts.length && out.length < root.columns; i++) {
                    if (parts[i] === "") continue;
                    out.push(Math.min(1, parseInt(parts[i]) / 1000));
                }
                if (out.length === root.columns) root.levels = out;
            }
        }
        onRunningChanged: if (!running) root.levels = new Array(root.columns).fill(0)
    }

    IpcHandler {
        target: "card"
        function toggle(x: int): void {
            root.cardX = Math.max(6, x);
            root.shown = !root.shown;
        }
        function hide(): void { root.shown = false; }
    }

    // ---------- bar widget ----------
    PanelWindow {
        id: barWin
        // Always shown (the ribbon rests when nothing plays), except fullscreen.
        visible: !root.fullscreen
        anchors { top: true; left: true }
        margins { top: root.slotY; left: root.slotX }
        exclusionMode: ExclusionMode.Ignore
        exclusiveZone: 0
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.namespace: "musicbar"
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
        implicitWidth: root.player !== null ? root.slotW : root.idleW
        implicitHeight: root.slotH
        color: "transparent"

        // Flat: no fill of its own and no hover box, Waybar's black box shows through.
        Item {
            anchors.fill: parent

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 6
                anchors.rightMargin: 6
                spacing: 8

                Canvas {
                    id: ribbon
                    Layout.preferredWidth: 56
                    Layout.preferredHeight: 18
                    Layout.alignment: Qt.AlignVCenter
                    antialiasing: true

                    onPaint: {
                        const ctx = getContext("2d");
                        ctx.reset();
                        const w = width, h = height, mid = h / 2;
                        const n = root.columns, v = root.eased;
                        const t = Date.now() / 1000;
                        // back to front: wide and faint -> narrow and solid
                        const layers = [[0.45, 1.0, 0.0], [0.65, 0.72, 2.1], [1.0, 0.46, 4.2]];
                        const steps = 48;
                        for (let k = 0; k < layers.length; k++) {
                            const alpha = layers[k][0], reach = layers[k][1], phase = layers[k][2];
                            const amps = [];
                            for (let j = 0; j <= steps; j++) {
                                const u = j / steps;
                                let pos = u * (n - 1) + Math.sin(t * 1.3 + phase + u * 3.0) * 0.5;
                                pos = Math.max(0, Math.min(n - 1, pos));
                                const i0 = Math.floor(pos), i1 = Math.min(n - 1, i0 + 1), f = pos - i0;
                                const lvl = v[i0] * (1 - f) + v[i1] * f;
                                const env = Math.pow(Math.sin(Math.PI * u), 0.7);   // pinched ends
                                const a = (0.6 + lvl * (mid - 1) * reach * 1.5) * env;
                                amps.push(Math.min(mid - 0.5, a));
                            }
                            ctx.beginPath();
                            ctx.moveTo(0, mid);
                            for (let j = 0; j <= steps; j++) ctx.lineTo(j / steps * w, mid - amps[j]);
                            for (let j = steps; j >= 0; j--) ctx.lineTo(j / steps * w, mid + amps[j]);
                            ctx.closePath();
                            ctx.fillStyle = Qt.rgba(1, 1, 1, alpha);
                            ctx.fill();
                        }
                    }

                    // Ease towards cava's values every frame: rise fast, fall gently.
                    FrameAnimation {
                        running: barWin.visible && (root.playing || ribbon.moving)
                        onTriggered: {
                            const s = root.eased.slice(), target = root.playing ? root.levels : null;
                            let moving = false;
                            for (let i = 0; i < s.length; i++) {
                                const goal = target ? target[i] : 0;
                                s[i] += (goal - s[i]) * (goal > s[i] ? 0.45 : 0.12);
                                if (s[i] > 0.005) moving = true;
                            }
                            root.eased = s;
                            ribbon.moving = moving;
                            ribbon.requestPaint();
                        }
                    }
                    property bool moving: false
                    Component.onCompleted: requestPaint()
                }

                Item {
                    id: titleBox
                    visible: root.player !== null
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    clip: true
                    readonly property real overflow: Math.max(0, title.implicitWidth - width)

                    Text {
                        id: title
                        anchors.verticalCenter: parent.verticalCenter
                        text: root.player ? root.player.trackTitle : ""
                        color: root.playing ? "white" : "#9a9a9a"
                        font.family: root.mono
                        font.bold: true
                        font.pixelSize: 13
                        onTextChanged: titleBox.restartWalk()
                    }

                    function restartWalk() {
                        walk.stop();
                        title.x = 0;
                        if (overflow > 0 && barWin.visible) walk.start();
                    }
                    onOverflowChanged: restartWalk()
                    Connections {
                        target: barWin
                        function onVisibleChanged() { titleBox.restartWalk(); }
                    }

                    // GNOME's walk: 1.6 s pause, 30 px/s to the end, 1.6 s pause, 0.5 s back.
                    SequentialAnimation {
                        id: walk
                        loops: Animation.Infinite
                        PauseAnimation { duration: 1600 }
                        NumberAnimation {
                            target: title; property: "x"; from: 0
                            to: -titleBox.overflow
                            duration: Math.max(1, titleBox.overflow / 30 * 1000)
                        }
                        PauseAnimation { duration: 1600 }
                        NumberAnimation {
                            target: title; property: "x"; to: 0
                            duration: 500; easing.type: Easing.InOutQuad
                        }
                    }
                }
            }

            MouseArea {
                anchors.fill: parent
                acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
                cursorShape: Qt.PointingHandCursor
                onClicked: m => {
                    if (!root.player) return;
                    if (m.button === Qt.LeftButton) {
                        root.cardX = root.slotX;
                        root.shown = !root.shown;
                    } else {
                        root.player.togglePlaying();
                    }
                }
                onWheel: w => {
                    if (!root.player) return;
                    if (w.angleDelta.y > 0) { if (root.player.canGoPrevious) root.player.previous(); }
                    else if (w.angleDelta.y < 0) { if (root.player.canGoNext) root.player.next(); }
                }
            }
        }
    }

    // ---------- card ----------
    PanelWindow {
        id: win
        visible: root.shown && root.player !== null
        anchors { top: true; left: true }
        margins { top: 6; left: root.cardX }
        exclusionMode: ExclusionMode.Normal
        exclusiveZone: 0
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.namespace: "musiccard"
        implicitWidth: 380
        implicitHeight: card.implicitHeight
        color: "transparent"

        // Click anywhere else and the card closes, like a GNOME popup.
        HyprlandFocusGrab {
            windows: [win, barWin]
            active: win.visible
            onCleared: root.shown = false
        }

        // Keep the position moving while the card is open.
        Timer {
            interval: 500; repeat: true
            running: win.visible && root.playing
            onTriggered: root.player.positionChanged()
        }

        Rectangle {
            id: card
            anchors.fill: parent
            implicitHeight: col.implicitHeight + 24
            color: "black"
            border.color: "#3a3a3a"
            border.width: 1
            radius: 0

            ColumnLayout {
                id: col
                anchors { left: parent.left; right: parent.right; top: parent.top; margins: 12 }
                spacing: 10

                RowLayout {
                    spacing: 12
                    Layout.fillWidth: true

                    Rectangle {
                        Layout.preferredWidth: 84
                        Layout.preferredHeight: 84
                        color: "#141414"
                        border.color: "#3a3a3a"
                        border.width: 1
                        radius: 0
                        clip: true
                        Image {
                            anchors.fill: parent
                            anchors.margins: 1
                            source: root.player ? root.player.trackArtUrl : ""
                            fillMode: Image.PreserveAspectCrop
                            asynchronous: true
                            visible: status === Image.Ready
                        }
                        Text {
                            anchors.centerIn: parent
                            text: "󰎆"
                            color: "#8a8a8a"
                            font.family: root.mono
                            font.pixelSize: 30
                            visible: !root.player || !root.player.trackArtUrl
                        }
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 3
                        Text {
                            Layout.fillWidth: true
                            text: root.player ? root.player.trackTitle : ""
                            color: "white"
                            font.family: root.mono; font.bold: true; font.pixelSize: 14
                            elide: Text.ElideRight
                        }
                        Text {
                            Layout.fillWidth: true
                            text: root.player ? root.player.trackArtist : ""
                            color: "#a8a8a8"
                            font.family: root.mono; font.pixelSize: 12
                            elide: Text.ElideRight
                        }
                        Text {
                            Layout.fillWidth: true
                            text: root.player ? root.player.identity : ""
                            color: "#6a6a6a"
                            font.family: root.mono; font.pixelSize: 11
                            elide: Text.ElideRight
                        }
                    }
                }

                // Seek bar: click or drag to move through the song.
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 2
                    visible: root.player !== null && root.player.lengthSupported && root.player.length > 0
                    Item {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 14
                        Rectangle {
                            anchors.verticalCenter: parent.verticalCenter
                            width: parent.width; height: 4; radius: 0
                            color: "#333333"
                            Rectangle {
                                height: parent.height; radius: 0
                                color: "white"
                                width: root.player && root.player.length > 0
                                    ? parent.width * Math.min(1, root.player.position / root.player.length) : 0
                            }
                        }
                        Rectangle {
                            width: 10; height: 10; radius: 0
                            color: "white"
                            anchors.verticalCenter: parent.verticalCenter
                            x: root.player && root.player.length > 0
                                ? (parent.width - width) * Math.min(1, root.player.position / root.player.length) : 0
                        }
                        MouseArea {
                            anchors.fill: parent
                            enabled: root.player !== null && root.player.canSeek
                            cursorShape: Qt.PointingHandCursor
                            function seekTo(mx) {
                                const f = Math.max(0, Math.min(1, mx / width));
                                root.player.position = f * root.player.length;
                            }
                            onPressed: m => seekTo(m.x)
                            onPositionChanged: m => { if (pressed) seekTo(m.x); }
                        }
                    }
                    RowLayout {
                        Layout.fillWidth: true
                        Text {
                            text: root.player ? root.fmt(root.player.position) : ""
                            color: "#8a8a8a"; font.family: root.mono; font.pixelSize: 11
                        }
                        Item { Layout.fillWidth: true }
                        Text {
                            text: root.player ? root.fmt(root.player.length) : ""
                            color: "#8a8a8a"; font.family: root.mono; font.pixelSize: 11
                        }
                    }
                }

                // Transport: shuffle, previous, play/pause, next, loop
                RowLayout {
                    Layout.alignment: Qt.AlignHCenter
                    spacing: 8

                    component Btn: Rectangle {
                        id: b
                        property string icon
                        property bool on: false
                        property bool big: false
                        signal clicked()
                        implicitWidth: big ? 44 : 34
                        implicitHeight: big ? 32 : 28
                        radius: 0
                        color: on || ma.containsMouse ? "white" : "black"
                        border.color: on || ma.containsMouse ? "white" : "#3a3a3a"
                        border.width: 1
                        Text {
                            anchors.centerIn: parent
                            text: b.icon
                            color: b.on || ma.containsMouse ? "black" : "white"
                            font.family: root.mono
                            font.pixelSize: b.big ? 17 : 14
                        }
                        MouseArea {
                            id: ma
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: b.clicked()
                        }
                    }

                    Btn {
                        icon: "󰒟"
                        visible: root.player !== null && root.player.shuffleSupported
                        on: root.player !== null && root.player.shuffle
                        onClicked: root.player.shuffle = !root.player.shuffle
                    }
                    Btn {
                        icon: "󰒮"
                        opacity: root.player && root.player.canGoPrevious ? 1 : 0.4
                        onClicked: if (root.player.canGoPrevious) root.player.previous()
                    }
                    Btn {
                        big: true
                        icon: root.playing ? "󰏤" : "󰐊"
                        onClicked: root.player.togglePlaying()
                    }
                    Btn {
                        icon: "󰒭"
                        opacity: root.player && root.player.canGoNext ? 1 : 0.4
                        onClicked: if (root.player.canGoNext) root.player.next()
                    }
                    Btn {
                        icon: root.player && root.player.loopState === MprisLoopState.Track ? "󰑘" : "󰑖"
                        visible: root.player !== null && root.player.loopSupported
                        on: root.player !== null && root.player.loopState !== MprisLoopState.None
                        onClicked: root.player.loopState =
                            root.player.loopState === MprisLoopState.None ? MprisLoopState.Playlist
                            : root.player.loopState === MprisLoopState.Playlist ? MprisLoopState.Track
                            : MprisLoopState.None
                    }
                }
            }
        }
    }
}
