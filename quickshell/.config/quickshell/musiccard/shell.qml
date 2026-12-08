// Music on the Hyprland bar, modelled on GNOME's "Now Playing Card" extension.
//  - Bar widget: a ribbon visualiser (three see-through layers that swell with
//    the music, drawn per pixel at 60 fps) and the song title, which slides
//    smoothly when it is too long: pause, walk to the end, pause, return.
//    With lyrics on (the 󰍬 icon), the title gives way to the line being sung
//    whenever the song has time-synced lyrics (lyrics.py finds and caches them).
//    It sits on top of an empty Waybar slot (custom/nowplaying).
//  - Card: cover art, seek bar and controls, dropping down under the widget.
// Start: qs -c musiccard -n            (Hyprland starts it from user_startup.lua)
// Card:  qs -c musiccard ipc call card toggle <x>
// Lyrics: in the bar by default. Click 󰍬 (or: qs -c musiccard ipc call lyrics
//         toggle) to move them to a floating two-line popup (drag it anywhere);
//         click again or its × to bring them back. Right-click 󰍬: lyrics off/on.
//         Scroll on 󰍬 to move the timing by 0.25 s (kept per song).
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
    // widths from Waybar CSS: #custom-nowplaying min-width 290, .lyrics 460,
    // .idle 122. Wide only while the bar shows lyric lines (popup mode, lyrics
    // off and songs without synced lyrics keep the bar compact); the flag
    // file below tells Waybar's NowPlaying.py which one.
    readonly property bool slotWide: lyricsMode === "bar" && hasLyrics && lyr.synced
    readonly property int slotW: slotWide ? 460 : 290
    readonly property int idleW: 122
    readonly property string wideFlag:
        (Quickshell.env("XDG_RUNTIME_DIR") || "/run/user/1000") + "/musiccard-lyrics-wide"
    Process { id: wideProc; onExited: if (wideTimer.pending) wideTimer.restart() }
    Timer {
        id: wideTimer
        interval: 30
        property bool pending: false
        onTriggered: {
            if (wideProc.running) { pending = true; return; }
            pending = false;
            wideProc.command = root.slotWide && root.player !== null
                ? ["touch", root.wideFlag] : ["rm", "-f", root.wideFlag];
            wideProc.running = true;
        }
    }
    function tellWaybar() { wideTimer.restart(); }
    onSlotWideChanged: tellWaybar()
    onPlayerChanged: tellWaybar()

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
            if (n === "fullscreen" || n === "workspace" || n === "focusedmon"
                || n === "closewindow" || n === "movewindow") fsCheck.restart();
        }
    }
    Component.onCompleted: { remeasure.restart(); tellWaybar(); }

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
    // Hide only for real fullscreen. Hyprland counts a maximized window as
    // "hasFullscreen" too (mode 1), but Waybar stays visible then, so ask which
    // mode it is (2 = fullscreen) whenever the workspace's state may change.
    readonly property bool wsHasFs: Hyprland.focusedWorkspace !== null
                                    && Hyprland.focusedWorkspace.hasFullscreen
    property bool realFs: false
    readonly property bool fullscreen: wsHasFs && realFs
    onWsHasFsChanged: fsCheck.restart()
    Timer { id: fsCheck; interval: 80; onTriggered: { fsProc.running = false; fsProc.running = root.wsHasFs; } }
    Process {
        id: fsProc
        command: ["sh", "-c", 'ws=$(hyprctl -j activeworkspace | jq .id) && hyprctl -j clients | jq --argjson ws "$ws" "any(.[]; .workspace.id == \\$ws and .fullscreen == 2)"']
        stdout: StdioCollector { onStreamFinished: root.realFs = text.trim() === "true" }
    }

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
                    Layout.preferredWidth: 110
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

                    // The song title, or the lyric line being sung. A new line
                    // fades up from just below.
                    Text {
                        id: title
                        anchors.verticalCenter: parent.verticalCenter
                        readonly property bool isLyric: root.flash === "" && root.lyricLine !== ""
                        text: root.flash !== "" ? root.flash
                            : isLyric ? root.lyricLine
                            : root.player ? root.player.trackTitle : ""
                        color: root.flash !== "" ? "#9a9a9a" : root.playing ? "white" : "#9a9a9a"
                        font.family: root.mono
                        font.bold: !isLyric
                        font.pixelSize: 13
                        transform: Translate { id: rise }
                        onTextChanged: { if (barWin.visible) enter.restart(); titleBox.restartWalk(); }
                    }
                    ParallelAnimation {
                        id: enter
                        NumberAnimation { target: title; property: "opacity"; from: 0; to: 1; duration: 180 }
                        NumberAnimation { target: rise; property: "y"; from: 5; to: 0; duration: 220; easing.type: Easing.OutCubic }
                    }

                    function restartWalk() {
                        walk.stop();
                        lyricWalk.stop();
                        title.x = 0;
                        if (overflow <= 0 || !barWin.visible) return;
                        if (title.isLyric) {
                            // reach the end of the line just before the next one
                            lyricWalk.duration = Math.max(400, root.lineDur * 1000 - 900);
                            if (root.playing) lyricWalk.start();
                        } else walk.start();
                    }
                    SequentialAnimation {
                        id: lyricWalk
                        property int duration: 1000
                        PauseAnimation { duration: 500 }
                        NumberAnimation {
                            target: title; property: "x"; from: 0
                            to: -titleBox.overflow
                            duration: lyricWalk.duration
                            easing.type: Easing.InOutSine
                        }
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

                // Lyrics mode. Bar: plain icon. Popup: inverse box. Off:
                // crossed-out microphone. Grey when the song has no synced lyrics.
                Rectangle {
                    id: lyricBtn
                    visible: root.player !== null
                    Layout.preferredWidth: 20
                    Layout.preferredHeight: 18
                    Layout.alignment: Qt.AlignVCenter
                    radius: 0
                    readonly property bool pop: root.lyricsMode === "float"
                    color: pop ? "white" : lyricHover.hovered ? "#2a2a2a" : "transparent"
                    Behavior on color { ColorAnimation { duration: 120 } }
                    Text {
                        anchors.centerIn: parent
                        text: root.lyricsMode !== "off" ? "󰍬" : "󰍭"
                        color: lyricBtn.pop ? (root.hasLyrics && root.lyr.synced ? "black" : "#6a6a6a")
                             : root.lyricsMode !== "off" && root.hasLyrics && root.lyr.synced ? "white" : "#5a5a5a"
                        font.family: root.mono
                        font.pixelSize: 13
                        Behavior on color { ColorAnimation { duration: 120 } }
                    }
                    HoverHandler { id: lyricHover }
                }
            }

            MouseArea {
                id: barMouse
                anchors.fill: parent
                acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
                cursorShape: Qt.PointingHandCursor
                onClicked: m => {
                    if (!root.player) return;
                    const p = lyricBtn.mapFromItem(barMouse, m.x, m.y);
                    if (lyricBtn.visible && p.x >= -4 && m.button !== Qt.MiddleButton) {
                        if (m.button === Qt.LeftButton) root.togglePopup();
                        else root.setLyricsMode(root.lyricsMode === "off" ? "bar" : "off");
                        return;
                    }
                    if (m.button === Qt.LeftButton) {
                        root.cardX = root.slotX;
                        root.shown = !root.shown;
                    } else {
                        root.player.togglePlaying();
                    }
                }
                onWheel: w => {
                    if (!root.player) return;
                    const p = lyricBtn.mapFromItem(barMouse, w.x, w.y);
                    if (lyricBtn.visible && p.x >= -4) {
                        // on 󰍬: up = lyrics sooner, down = later
                        if (root.hasLyrics && root.lyr.synced && w.angleDelta.y !== 0)
                            root.nudge(w.angleDelta.y > 0 ? 0.25 : -0.25);
                        return;
                    }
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

    // ---------- lyrics ----------
    // lyrics.py looks each song up once (LRCLIB, then YouTube Music) and
    // caches it. When the song has time-synced lyrics, the bar shows the line
    // being sung in place of the title. A single-shot timer aimed at the next
    // line drives it, so nothing runs between lines, while paused or with
    // lyrics off.
    // "bar" | "float" | "off", and the popup's place; kept in ~/.cache/musiccard
    property string lyricsMode: "bar"
    property int floatX: -1
    property int floatY: 64
    property var lyr: ({ source: "", synced: false, lines: [], offset: 0 })
    property string lyrFor: ""          // the track `lyr` belongs to
    property string fetchFor: ""        // the track being looked up
    property int curLine: -1
    property real lineDur: 3            // seconds the current line stays
    property string flash: ""           // brief note in place of the text (offset)
    readonly property string trackId: player && player.trackTitle
        ? player.trackTitle + "\n" + player.trackArtist : ""
    readonly property bool hasLyrics: lyrFor !== "" && lyrFor === trackId && lyr.lines.length > 0
    readonly property bool following: lyricsMode !== "off" && hasLyrics && lyr.synced && player !== null
                                      && (lyricsMode === "float" || barWin.visible)
    function lineText(i) {
        return i >= 0 && i < lyr.lines.length ? (lyr.lines[i].s || "♪") : "";
    }
    readonly property string lyricLine: following && lyricsMode === "bar" ? lineText(curLine) : ""
    readonly property string lyricsScript:
        Qt.resolvedUrl("lyrics.py").toString().replace("file://", "")
    readonly property string prefFile:
        (Quickshell.env("XDG_CACHE_HOME") || Quickshell.env("HOME") + "/.cache") + "/musiccard/lyrics-mode"

    // prefs file: "<mode> <popup x> <popup y>"
    Process {
        running: true
        command: ["cat", root.prefFile]
        stdout: StdioCollector {
            onStreamFinished: {
                const f = text.trim().split(/\s+/);
                // the popup is opened on demand; every start is in the bar
                if (f[0] === "off") root.lyricsMode = "off";
                if (f.length >= 3 && !isNaN(+f[1]) && !isNaN(+f[2])) { root.floatX = +f[1]; root.floatY = +f[2]; }
            }
        }
    }
    Process { id: prefProc }
    function savePrefs() {
        prefProc.command = ["sh", "-c", 'mkdir -p "$(dirname "$1")" && printf "%s\\n" "$2" > "$1"', "sh",
                            root.prefFile, root.lyricsMode + " " + root.floatX + " " + root.floatY];
        prefProc.running = true;
    }
    function setLyricsMode(m) {
        root.lyricsMode = m;
        root.savePrefs();
        root.syncLine();
    }
    // 󰍬: bar <-> popup (from "off" it turns lyrics back on, in the popup)
    function togglePopup() { root.setLyricsMode(root.lyricsMode === "float" ? "bar" : "float"); }

    onTrackIdChanged: { root.curLine = -1; lyricsDebounce.restart(); }
    onFollowingChanged: root.syncLine()
    onLyricsModeChanged: root.syncLine()
    // The browser sends title, artist and length one after another; wait for all.
    Timer { id: lyricsDebounce; interval: 700; onTriggered: root.fetchLyrics() }

    function fetchLyrics() {
        if (!root.trackId) return;
        if (lyricsProc.running) return;            // finished handler re-checks
        const p = root.player;
        root.fetchFor = root.trackId;
        lyricsProc.command = ["python3", root.lyricsScript, "get",
            p.trackTitle, p.trackArtist || "", p.trackAlbum || "",
            String(p.lengthSupported ? Math.round(p.length) : 0)];
        lyricsProc.running = true;
    }

    Process {
        id: lyricsProc
        stdout: StdioCollector {
            onStreamFinished: {
                let r = { source: "", synced: false, lines: [], offset: 0 };
                try { r = JSON.parse(text); } catch (e) {}
                root.lyr = r;
                root.lyrFor = root.fetchFor;
            }
        }
        onRunningChanged: {
            if (running) return;
            if (root.fetchFor !== root.trackId) Qt.callLater(root.fetchLyrics);
            else Qt.callLater(root.syncLine);
        }
    }

    Process { id: offsetProc }
    Timer { id: flashTimer; interval: 1100; onTriggered: root.flash = "" }
    function nudge(d) {
        const r = Object.assign({}, root.lyr);
        r.offset = Math.round(((r.offset || 0) + d) * 100) / 100;
        root.lyr = r;
        root.flash = "󰔛 " + (r.offset > 0 ? "+" : r.offset < 0 ? "−" : "±")
                     + Math.abs(r.offset).toFixed(2) + " s";
        flashTimer.restart();
        const p = root.player;
        offsetProc.command = ["python3", root.lyricsScript, "offset",
                              p.trackTitle, p.trackArtist || "", String(r.offset)];
        offsetProc.running = true;
        root.syncLine();
    }

    // last line whose time has come
    function lineAt(t) {
        const L = root.lyr.lines;
        let lo = 0, hi = L.length - 1, ans = -1;
        while (lo <= hi) {
            const m = (lo + hi) >> 1;
            if (L[m].t <= t) { ans = m; lo = m + 1; } else hi = m - 1;
        }
        return ans;
    }
    function syncLine() {
        lineTimer.stop();
        if (!root.following) return;
        const L = root.lyr.lines;
        const t = root.player.position + (root.lyr.offset || 0);
        const i = root.lineAt(t), n = i + 1;
        root.lineDur = n < L.length ? Math.max(0.5, L[n].t - Math.max(t, i >= 0 ? L[i].t : t))
                                    : 4;
        root.curLine = i;
        if (!root.player.isPlaying || n >= L.length) return;
        lineTimer.interval = Math.max(40, Math.ceil((L[n].t - t) * 1000) + 20);
        lineTimer.start();
    }
    Timer { id: lineTimer; onTriggered: root.syncLine() }
    // Re-check now and then for seeks the browser did not announce.
    Timer {
        interval: 2500; repeat: true
        running: root.following && root.playing
        onTriggered: root.syncLine()
    }
    Connections {
        target: root.player
        ignoreUnknownSignals: true
        function onPositionChanged() { root.syncLine(); }
        function onIsPlayingChanged() { root.syncLine(); }
    }

    IpcHandler {
        target: "lyrics"
        function toggle(): void { root.togglePopup(); }
        function mode(m: string): void {
            if (["bar", "float", "off"].indexOf(m) < 0) return;
            root.lyricsMode = m; root.savePrefs(); root.syncLine();
        }
    }

    // ---------- floating lyrics popup ----------
    // Current line (white) over the next one (grey). It sits on the overlay
    // layer, so it stays above every window, fullscreen included. Drag it
    // anywhere; the place is kept. It never takes keyboard focus.
    PanelWindow {
        id: floatWin
        visible: root.lyricsMode === "float" && root.following
        anchors { top: true; left: true }
        margins {
            left: root.floatX >= 0 ? root.floatX
                : Math.max(0, Math.round(((floatWin.screen ? floatWin.screen.width : 1920) - floatWin.implicitWidth) / 2))
            top: root.floatY
        }
        exclusionMode: ExclusionMode.Ignore
        exclusiveZone: 0
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.namespace: "musiclyrics"
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
        implicitWidth: 560
        implicitHeight: 62
        color: "transparent"

        Rectangle {
            anchors.fill: parent
            color: "black"
            border.color: drag.pressed ? "white" : "#3a3a3a"
            border.width: 1
            radius: 0
            Behavior on border.color { ColorAnimation { duration: 120 } }

            Column {
                id: pair
                anchors { left: parent.left; right: parent.right; verticalCenter: parent.verticalCenter
                          leftMargin: 16; rightMargin: 16 }
                spacing: 3
                transform: Translate { id: pairRise }

                Text {
                    id: nowLine
                    width: parent.width
                    text: root.lineText(root.curLine) || (root.player ? root.player.trackTitle : "")
                    color: root.playing ? "white" : "#9a9a9a"
                    font.family: root.mono; font.bold: true; font.pixelSize: 16
                    horizontalAlignment: Text.AlignHCenter
                    elide: Text.ElideRight
                    fontSizeMode: Text.HorizontalFit
                    minimumPixelSize: 11
                    onTextChanged: if (floatWin.visible) swap.restart()
                }
                Text {
                    width: parent.width
                    text: root.lineText(root.curLine + 1)
                    color: "#6a6a6a"
                    font.family: root.mono; font.pixelSize: 12
                    horizontalAlignment: Text.AlignHCenter
                    elide: Text.ElideRight
                    fontSizeMode: Text.HorizontalFit
                    minimumPixelSize: 10
                }
            }
            // the next line moves up into place
            ParallelAnimation {
                id: swap
                NumberAnimation { target: pair; property: "opacity"; from: 0.25; to: 1; duration: 200 }
                NumberAnimation { target: pairRise; property: "y"; from: 8; to: 0; duration: 260; easing.type: Easing.OutCubic }
            }

            // Drag to move. The window shifts under the pointer, so the
            // pointer's offset from where it was pressed is the step to take.
            MouseArea {
                id: drag
                anchors.fill: parent
                hoverEnabled: true
                acceptedButtons: Qt.LeftButton | Qt.MiddleButton
                cursorShape: pressed ? Qt.ClosedHandCursor : Qt.OpenHandCursor
                property real px: 0
                property real py: 0
                onPressed: m => {
                    px = m.x; py = m.y;
                    if (root.floatX < 0) root.floatX = floatWin.margins.left;
                }
                onPositionChanged: m => {
                    if (!pressed || m.buttons !== Qt.LeftButton) return;
                    const W = floatWin.screen ? floatWin.screen.width : 1920;
                    const H = floatWin.screen ? floatWin.screen.height : 1080;
                    root.floatX = Math.max(0, Math.min(W - floatWin.implicitWidth, Math.round(root.floatX + m.x - px)));
                    root.floatY = Math.max(0, Math.min(H - floatWin.implicitHeight, Math.round(root.floatY + m.y - py)));
                }
                onReleased: root.savePrefs()
                // middle-click: play/pause, like the bar widget
                onClicked: m => { if (m.button === Qt.MiddleButton && root.player) root.player.togglePlaying(); }
            }

            // × on hover: back to lyrics in the bar
            Rectangle {
                anchors { top: parent.top; right: parent.right; margins: 1 }
                width: 18; height: 18
                radius: 0
                visible: drag.containsMouse || closeMa.containsMouse
                color: closeMa.containsMouse ? "white" : "black"
                Text {
                    anchors.centerIn: parent
                    text: "󰅖"
                    color: closeMa.containsMouse ? "black" : "#8a8a8a"
                    font.family: root.mono; font.pixelSize: 11
                }
                MouseArea {
                    id: closeMa
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: { root.lyricsMode = "bar"; root.savePrefs(); }
                }
            }
        }
    }
}
