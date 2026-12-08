// Music on the Hyprland bar, modelled on GNOME's "Now Playing Card" extension.
//  - Bar widget: a ribbon visualiser (three see-through layers that swell with
//    the music, drawn per pixel at 60 fps) and the song title, which slides
//    smoothly when it is too long: pause, walk to the end, pause, return.
//    It sits on top of an empty Waybar slot (custom/nowplaying).
//  - Card: cover art, seek bar and controls, dropping down under the widget.
// Start: qs -c musiccard -n            (Hyprland starts it from user_startup.lua)
// Card:  qs -c musiccard ipc call card toggle <x>
// Lyrics: the 󰍬 icon at the right of the widget, or
//         qs -c musiccard ipc call lyrics toggle   (lyrics.py fetches and caches)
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
            if (root.shown) root.lyricsShown = false;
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

                // Lyrics toggle: grey while there are none, white when there
                // are, inverse while the dropdown is open.
                Rectangle {
                    id: lyricBtn
                    visible: root.player !== null
                    Layout.preferredWidth: 20
                    Layout.preferredHeight: 18
                    Layout.alignment: Qt.AlignVCenter
                    radius: 0
                    readonly property bool open: lyricsWin.visible
                    readonly property bool hot: lyricHover.hovered && root.hasLyrics
                    color: open ? "white" : hot ? "#2a2a2a" : "transparent"
                    Behavior on color { ColorAnimation { duration: 120 } }
                    Text {
                        anchors.centerIn: parent
                        text: "󰍬"
                        color: lyricBtn.open ? "black" : root.hasLyrics ? "white" : "#5a5a5a"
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
                    if (m.button === Qt.LeftButton) {
                        const p = lyricBtn.mapFromItem(barMouse, m.x, m.y);
                        if (lyricBtn.visible && p.x >= -4) {
                            root.toggleLyrics();
                            return;
                        }
                        root.cardX = root.slotX;
                        root.shown = !root.shown;
                        if (root.shown) root.lyricsShown = false;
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

    // ---------- lyrics ----------
    // lyrics.py looks the song up once per track (LRCLIB, then YouTube Music)
    // and caches it. Synced lyrics follow the player with one single-shot
    // timer aimed at the next line, so nothing runs between lines and nothing
    // at all while the dropdown is closed or the music is paused.
    property bool lyricsShown: false
    property var lyr: ({ source: "", synced: false, lines: [], offset: 0 })
    property string lyrFor: ""          // the track `lyr` belongs to
    property string fetchFor: ""        // the track being looked up
    property int curLine: -1
    readonly property string trackId: player && player.trackTitle
        ? player.trackTitle + "\n" + player.trackArtist : ""
    readonly property bool hasLyrics: lyrFor !== "" && lyrFor === trackId && lyr.lines.length > 0
    readonly property bool lyricsFetching: lyricsProc.running || lyricsDebounce.running
    readonly property string lyricsScript:
        Qt.resolvedUrl("lyrics.py").toString().replace("file://", "")

    function toggleLyrics() {
        if (!root.player) return;
        if (!root.lyricsShown && !root.hasLyrics) {
            // nothing to show yet: look again (a miss is cached for days, so
            // this is only a network call for a new song)
            root.fetchLyrics();
            return;
        }
        root.lyricsShown = !root.lyricsShown;
        if (root.lyricsShown) root.shown = false;
    }

    onTrackIdChanged: { root.curLine = -1; lyricsDebounce.restart(); }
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
                try {
                    const r = JSON.parse(text);
                    root.lyr = r;
                    root.lyrFor = root.fetchFor;
                } catch (e) {
                    root.lyr = { source: "", synced: false, lines: [], offset: 0 };
                    root.lyrFor = root.fetchFor;
                }
            }
        }
        onRunningChanged: {
            if (running) return;
            if (root.fetchFor !== root.trackId) Qt.callLater(root.fetchLyrics);
            else if (!root.hasLyrics) root.lyricsShown = false;   // none: close
            else Qt.callLater(root.syncLine);
        }
    }

    Process { id: offsetProc }
    function nudge(d) {
        const r = Object.assign({}, root.lyr);
        r.offset = Math.round(((r.offset || 0) + d) * 100) / 100;
        root.lyr = r;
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
        if (!lyricsWin.visible || !root.hasLyrics || !root.lyr.synced || !root.player) return;
        const t = root.player.position + (root.lyr.offset || 0);
        root.curLine = root.lineAt(t);
        if (!root.player.isPlaying) return;
        const L = root.lyr.lines, n = root.curLine + 1;
        if (n >= L.length) return;
        lineTimer.interval = Math.max(40, Math.ceil((L[n].t - t) * 1000) + 20);
        lineTimer.start();
    }
    Timer { id: lineTimer; onTriggered: root.syncLine() }
    // Re-check now and then for seeks the browser did not announce.
    Timer {
        interval: 2500; repeat: true
        running: lyricsWin.visible && root.playing && root.lyr.synced
        onTriggered: root.syncLine()
    }
    Connections {
        target: root.player
        ignoreUnknownSignals: true
        function onPositionChanged() { root.syncLine(); }
        function onIsPlayingChanged() { root.syncLine(); }
    }

    PanelWindow {
        id: lyricsWin
        visible: root.lyricsShown && root.hasLyrics && !root.fullscreen
        anchors { top: true; left: true }
        margins { top: 6; left: root.slotX }
        exclusionMode: ExclusionMode.Normal
        exclusiveZone: 0
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.namespace: "musiclyrics"
        // Three lines: the one before, the one being sung, the one after.
        readonly property int rowH: 26
        implicitWidth: 420
        implicitHeight: 52 + 3 * rowH + 12
        color: "transparent"
        onVisibleChanged: {
            if (visible) { lyricView.follow = true; root.syncLine(); lyricView.recenter(false); }
            else lineTimer.stop();
        }

        HyprlandFocusGrab {
            windows: [lyricsWin, barWin]
            active: lyricsWin.visible
            onCleared: root.lyricsShown = false
        }

        Rectangle {
            anchors.fill: parent
            color: "black"
            border.color: "#3a3a3a"
            border.width: 1
            radius: 0

            // header: song, where the lyrics came from, sync offset
            RowLayout {
                id: head
                anchors { left: parent.left; right: parent.right; top: parent.top
                          leftMargin: 12; rightMargin: 10; topMargin: 9 }
                height: 34
                spacing: 8

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 1
                    Text {
                        Layout.fillWidth: true
                        text: root.player ? root.player.trackTitle : ""
                        color: "white"
                        font.family: root.mono; font.bold: true; font.pixelSize: 13
                        elide: Text.ElideRight
                    }
                    Text {
                        Layout.fillWidth: true
                        text: root.player ? root.player.trackArtist : ""
                        color: "#8a8a8a"
                        font.family: root.mono; font.pixelSize: 11
                        elide: Text.ElideRight
                    }
                }

                component Chip: Rectangle {
                    id: chip
                    property string label
                    property bool button: false
                    signal clicked()
                    implicitWidth: chipText.implicitWidth + 12
                    implicitHeight: 20
                    radius: 0
                    color: button && chipMa.containsMouse ? "white" : "black"
                    border.color: button && chipMa.containsMouse ? "white" : "#3a3a3a"
                    border.width: 1
                    Text {
                        id: chipText
                        anchors.centerIn: parent
                        text: chip.label
                        color: chip.button && chipMa.containsMouse ? "black"
                             : chip.button ? "white" : "#8a8a8a"
                        font.family: root.mono; font.pixelSize: 10; font.bold: chip.button
                    }
                    MouseArea {
                        id: chipMa
                        anchors.fill: parent
                        enabled: chip.button
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: chip.clicked()
                    }
                }

                RowLayout {
                    spacing: -1          // shared 1 px borders
                    visible: root.lyr.synced
                    Chip { label: "−"; button: true; implicitWidth: 20; onClicked: root.nudge(-0.25) }
                    Chip {
                        readonly property real o: root.lyr.offset || 0
                        label: (o > 0 ? "+" : o < 0 ? "−" : "±") + Math.abs(o).toFixed(2) + "s"
                    }
                    Chip { label: "+"; button: true; implicitWidth: 20; onClicked: root.nudge(0.25) }
                }
                Chip {
                    label: (root.lyr.synced ? "SYNCED" : "PLAIN") + " · " + (root.lyr.source || "")
                }
            }

            Rectangle {
                id: rule
                anchors { left: parent.left; right: parent.right; top: head.bottom
                          leftMargin: 1; rightMargin: 1; topMargin: 8 }
                height: 1
                color: "#242424"
            }

            Flickable {
                id: lyricView
                anchors { left: parent.left; right: parent.right; top: rule.bottom; bottom: parent.bottom
                          leftMargin: 14; rightMargin: 14; topMargin: 6; bottomMargin: 7 }
                clip: true
                contentWidth: width
                contentHeight: lines.implicitHeight
                boundsBehavior: Flickable.StopAtBounds
                // pad so the first and last lines can sit in the middle
                readonly property real pad: root.lyr.synced ? (height - lyricsWin.rowH) / 2 : 0
                property bool follow: true

                function recenter(animate) {
                    if (!root.lyr.synced || !follow) return;
                    const it = rep.itemAt(Math.max(0, root.curLine));
                    if (!it) return;
                    const target = Math.max(0, Math.min(contentHeight - height,
                                   it.y + it.height / 2 - height / 2));
                    glide.stop();
                    if (animate) { glide.to = target; glide.start(); }
                    else contentY = target;
                }
                NumberAnimation {
                    id: glide
                    target: lyricView; property: "contentY"
                    duration: 350; easing.type: Easing.OutCubic
                }
                Connections {
                    target: root
                    function onCurLineChanged() { lyricView.recenter(true); }
                    function onLyrChanged() { lyricView.contentY = 0; lyricView.follow = true; lyricView.recenter(false); }
                }
                // Scrolling by hand pauses following for a few seconds.
                onMovementStarted: { glide.stop(); follow = false; resume.restart(); }
                Timer { id: resume; interval: 4000; onTriggered: { lyricView.follow = true; lyricView.recenter(true); } }
                WheelHandler {
                    onWheel: e => {
                        glide.stop();
                        lyricView.follow = false; resume.restart();
                        lyricView.contentY = Math.max(0, Math.min(lyricView.contentHeight - lyricView.height,
                                                    lyricView.contentY - e.angleDelta.y / 2));
                    }
                }

                Column {
                    id: lines
                    width: lyricView.width
                    topPadding: lyricView.pad
                    bottomPadding: lyricView.pad
                    spacing: 0

                    Repeater {
                        id: rep
                        model: root.lyr.lines
                        delegate: Text {
                            id: line
                            required property var modelData
                            required property int index
                            readonly property bool synced: root.lyr.synced
                            readonly property int dist: root.curLine < 0 ? 3 : Math.abs(index - root.curLine)
                            readonly property bool current: synced && index === root.curLine
                            width: lines.width
                            height: lyricsWin.rowH
                            text: modelData.s !== "" ? modelData.s : (synced ? "♪" : " ")
                            // one row per line: long lines shrink, then elide
                            elide: Text.ElideRight
                            fontSizeMode: Text.HorizontalFit
                            minimumPixelSize: 11
                            horizontalAlignment: Text.AlignHCenter
                            verticalAlignment: Text.AlignVCenter
                            font.family: root.mono
                            font.pixelSize: 14
                            font.bold: current
                            color: !synced ? "#cfcfcf"
                                 : current ? "white"
                                 : lineMa.containsMouse ? "#bdbdbd" : "#6a6a6a"
                            opacity: !synced || current ? 1 : Math.max(0.3, 1 - dist * 0.25)
                            Behavior on color { ColorAnimation { duration: 260 } }
                            Behavior on opacity { NumberAnimation { duration: 260 } }

                            MouseArea {
                                id: lineMa
                                anchors.fill: parent
                                enabled: line.synced && root.player !== null && root.player.canSeek
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    root.player.position = Math.max(0, line.modelData.t - (root.lyr.offset || 0) + 0.05);
                                    lyricView.follow = true;
                                    Qt.callLater(root.syncLine);
                                }
                            }
                        }
                    }
                }
            }

            // soft fade at the top and bottom edges of the lyrics
            Rectangle {
                anchors { left: parent.left; right: parent.right; top: rule.bottom; leftMargin: 1; rightMargin: 1 }
                height: 8
                gradient: Gradient {
                    GradientStop { position: 0; color: "black" }
                    GradientStop { position: 1; color: "transparent" }
                }
            }
            Rectangle {
                anchors { left: parent.left; right: parent.right; bottom: parent.bottom
                          leftMargin: 1; rightMargin: 1; bottomMargin: 1 }
                height: 8
                gradient: Gradient {
                    GradientStop { position: 0; color: "transparent" }
                    GradientStop { position: 1; color: "black" }
                }
            }
        }
    }

    IpcHandler {
        target: "lyrics"
        function toggle(): void { root.toggleLyrics(); }
        function hide(): void { root.lyricsShown = false; }
    }
}
