// Lyrics Line: the line being sung, in GNOME's top bar, and a dropdown with
// the synced lyrics. GNOME version of the Hyprland music widget's lyrics
// (~/.config/quickshell/musiccard); both use ~/.local/bin/lyrics-fetch, so
// sources (LRCLIB, then YouTube Music), English-letter lyrics, the cache
// (~/.cache/musiccard/lyrics) and per-song timing offsets are shared.
//
// CPU: nothing runs while paused or with no player. While playing, one
// single-shot timer aims at the next line, and the real position is
// re-read from the player only on events (seek, play/pause, new track)
// plus a cheap check every 10 s for seeks a player does not announce.

import GLib from 'gi://GLib';
import Gio from 'gi://Gio';
import GObject from 'gi://GObject';
import St from 'gi://St';
import Clutter from 'gi://Clutter';
import Pango from 'gi://Pango';
import Meta from 'gi://Meta';

import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import * as PanelMenu from 'resource:///org/gnome/shell/ui/panelMenu.js';
import * as PopupMenu from 'resource:///org/gnome/shell/ui/popupMenu.js';
import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';

const MPRIS_PREFIX = 'org.mpris.MediaPlayer2.';
const MPRIS_PATH = '/org/mpris/MediaPlayer2';
const PLAYER_IFACE = 'org.mpris.MediaPlayer2.Player';
const SCRIPT = GLib.build_filenamev([GLib.get_home_dir(), '.local', 'bin', 'lyrics-fetch']);
const DRIFT_CHECK_S = 10;
// LYRICS_LINE_DEBUG=1 in gnome-shell's environment logs what the extension
// does (used by the headless test); "open" also opens the dropdown once,
// "popup" the floating popup.
const DEBUG = GLib.getenv('LYRICS_LINE_DEBUG') ?? '';
const dbg = msg => { if (DEBUG) console.log(`lyrics-line: ${msg}`); };

function unpackMeta(v) {
    const out = {title: '', artist: '', album: '', length: 0, trackId: ''};
    if (!v) return out;
    const m = v.recursiveUnpack ? v.recursiveUnpack() : v;
    out.title = m['xesam:title'] ?? '';
    const a = m['xesam:artist'];
    out.artist = Array.isArray(a) ? a.join(', ') : (a ?? '');
    out.album = m['xesam:album'] ?? '';
    out.length = Number(m['mpris:length'] ?? 0) / 1e6;
    out.trackId = m['mpris:trackid'] ?? '';
    return out;
}

// One MPRIS player: cached PlaybackStatus/Metadata, Seeked, and Position on demand.
class Player {
    constructor(busName, onChange) {
        this.busName = busName;
        this.status = 'Stopped';
        this.meta = unpackMeta(null);
        this._onChange = onChange;
        this._bus = Gio.DBus.session;
        this._propsSub = this._bus.signal_subscribe(busName, 'org.freedesktop.DBus.Properties',
            'PropertiesChanged', MPRIS_PATH, null, Gio.DBusSignalFlags.NONE,
            (_c, _s, _p, _i, _sig, params) => {
                const [iface, changed] = params.deepUnpack();
                if (iface !== PLAYER_IFACE) return;
                let hit = false;
                if (changed.PlaybackStatus) { this.status = changed.PlaybackStatus.deepUnpack(); hit = true; }
                if (changed.Metadata) { this.meta = unpackMeta(changed.Metadata); hit = true; }
                if (hit) this._onChange(this, 'props');
            });
        this._seekSub = this._bus.signal_subscribe(busName, PLAYER_IFACE, 'Seeked', MPRIS_PATH,
            null, Gio.DBusSignalFlags.NONE, () => this._onChange(this, 'seeked'));
        this._bus.call(busName, MPRIS_PATH, 'org.freedesktop.DBus.Properties', 'GetAll',
            new GLib.Variant('(s)', [PLAYER_IFACE]), null, Gio.DBusCallFlags.NONE, 2000, null,
            (conn, res) => {
                try {
                    const [props] = conn.call_finish(res).deepUnpack();
                    if (props.PlaybackStatus) this.status = props.PlaybackStatus.deepUnpack();
                    if (props.Metadata) this.meta = unpackMeta(props.Metadata);
                    this._onChange(this, 'props');
                } catch (e) { /* player went away */ }
            });
    }

    get playing() { return this.status === 'Playing'; }

    // position in seconds, with the monotonic time it was read at
    getPosition(cb) {
        this._bus.call(this.busName, MPRIS_PATH, 'org.freedesktop.DBus.Properties', 'Get',
            new GLib.Variant('(ss)', [PLAYER_IFACE, 'Position']), null, Gio.DBusCallFlags.NONE,
            1000, null, (conn, res) => {
                try {
                    const [v] = conn.call_finish(res).deepUnpack();
                    cb(Number(v.deepUnpack()) / 1e6, GLib.get_monotonic_time());
                } catch (e) { cb(null); }
            });
    }

    playPause() {
        this._bus.call(this.busName, MPRIS_PATH, PLAYER_IFACE, 'PlayPause', null, null,
            Gio.DBusCallFlags.NONE, 1000, null, null);
    }

    setPosition(seconds) {
        if (!this.meta.trackId) return;
        this._bus.call(this.busName, MPRIS_PATH, PLAYER_IFACE, 'SetPosition',
            new GLib.Variant('(ox)', [this.meta.trackId, Math.round(seconds * 1e6)]),
            null, Gio.DBusCallFlags.NONE, 1000, null, null);
    }

    destroy() {
        this._bus.signal_unsubscribe(this._propsSub);
        this._bus.signal_unsubscribe(this._seekSub);
    }
}

// ---------- floating popup (right-click the lyric line) ----------
// Just the current line and the next one, with a soft shadow. Hovering it
// fades in a frosted glass panel (GNOME's own blur, like blur-my-shell's
// panel) to show it can be dragged. It sits above all windows, fullscreen
// included; drag it anywhere and the place is kept. Middle-click: play or
// pause. Right-click: close.
const POP_W = 720;
const POP_H = 96;
// a little clear space around the glass, inside the popup's own area, so
// nothing it draws (the text shadow) falls outside what GNOME repaints
// when it moves. The glass has no drop shadow: it left faint outlines.
const POP_PAD = 8;
const POP_FILE = GLib.build_filenamev([GLib.get_user_cache_dir(), 'musiccard', 'gnome-lyrics-popup']);

function setCursor(name) {
    try { global.display.set_cursor(Meta.Cursor[name] ?? Meta.Cursor.DEFAULT); } catch (e) { /* cosmetic */ }
}

const LyricsPopup = GObject.registerClass(
class LyricsPopup extends St.Widget {
    _init(owner) {
        super._init({
            style_class: 'lyrics-pop',
            reactive: true,
            track_hover: true,
            layout_manager: new Clutter.BinLayout(),
            width: POP_W + 2 * POP_PAD,
            height: POP_H + 2 * POP_PAD,
            visible: false,
        });
        this._owner = owner;
        this.connect('destroy', () => this._onDestroy());

        // glass: a smoked, rounded panel like GNOME's OSD bubbles, hidden
        // until hovered. (A live background blur flickered and showed seams
        // while the popup moved, so the glass is a tint, not a blur.)
        const inset = {margin_left: POP_PAD, margin_right: POP_PAD, margin_top: POP_PAD, margin_bottom: POP_PAD};
        this._tint = new St.Widget({style_class: 'lyrics-pop-glass', x_expand: true, y_expand: true, opacity: 0, ...inset});
        this.add_child(this._tint);

        const text = new St.BoxLayout({
            vertical: true, x_expand: true, y_expand: true,
            x_align: Clutter.ActorAlign.FILL, y_align: Clutter.ActorAlign.CENTER,
            style_class: 'lyrics-pop-text', ...inset,
        });
        this._now = new St.Label({style_class: 'lyrics-pop-now', x_expand: true});
        this._next = new St.Label({style_class: 'lyrics-pop-next', x_expand: true});
        for (const l of [this._now, this._next]) {
            l.clutter_text.ellipsize = Pango.EllipsizeMode.END;
            text.add_child(l);
        }
        this._text = text;
        this.add_child(text);

        this.connect('notify::hover', () => {
            dbg(`popup hover ${this.hover}`);
            this._glass(this.hover || !!this._grab);
        });
        this._loadPos();
        Main.layoutManager.addTopChrome(this, {trackFullscreen: false});
    }

    // only the glass itself takes the mouse, not the clear space around it
    vfunc_pick(context) {
        if (!this.reactive || !this.mapped) return;
        this.pick_box(context, new Clutter.ActorBox({
            x1: POP_PAD, y1: POP_PAD, x2: POP_PAD + POP_W, y2: POP_PAD + POP_H}));
    }

    _glass(on) {
        this._tint.ease({opacity: on ? 255 : 0, duration: 220, mode: Clutter.AnimationMode.EASE_OUT_QUAD});
    }

    setLines(now, next, playing, animate) {
        if (this._now.text !== now) {
            this._now.text = now;
            this._next.text = next;
            if (animate && this.visible) {
                // a short slide with only a slight dim: a deep fade read as
                // a blink on every new line
                this._text.opacity = 200;
                this._text.translation_y = 6;
                this._text.ease({opacity: 255, translation_y: 0, duration: 220,
                    mode: Clutter.AnimationMode.EASE_OUT_CUBIC});
            }
        } else {
            this._next.text = next;
        }
        if (playing) this._now.remove_style_pseudo_class('paused');
        else this._now.add_style_pseudo_class('paused');
    }

    // ---- position ----
    _monitor() { return Main.layoutManager.primaryMonitor; }

    _loadPos() {
        const m = this._monitor();
        let x = m.x + Math.round((m.width - POP_W) / 2), y = m.y + m.height - POP_H - 110;
        try {
            const [ok, bytes] = GLib.file_get_contents(POP_FILE);
            if (ok) {
                const [sx, sy] = new TextDecoder().decode(bytes).trim().split(/\s+/).map(Number);
                if (Number.isFinite(sx) && Number.isFinite(sy)) { x = sx; y = sy; }
            }
        } catch (e) { /* first run */ }
        this._place(x, y);
    }

    // x, y: where the glass's top-left goes (that is what the file stores)
    _place(x, y) {
        const m = this._monitor();
        this.set_position(
            Math.round(Math.max(m.x, Math.min(m.x + m.width - POP_W, x))) - POP_PAD,
            Math.round(Math.max(m.y, Math.min(m.y + m.height - POP_H, y))) - POP_PAD);
    }

    _savePos() {
        const x = this.x + POP_PAD, y = this.y + POP_PAD;
        dbg(`popup moved to ${x},${y}`);
        try {
            GLib.mkdir_with_parents(GLib.path_get_dirname(POP_FILE), 0o755);
            GLib.file_set_contents(POP_FILE, `${x} ${y}\n`);
        } catch (e) { logError(e, 'lyrics-line'); }
    }

    // ---- mouse: drag with the left button, middle = play/pause, right = close ----
    vfunc_button_press_event(event) {
        const b = event.get_button();
        dbg(`popup press ${b}`);
        if (b === Clutter.BUTTON_MIDDLE) { this._owner._player?.playPause(); return Clutter.EVENT_STOP; }
        if (b === Clutter.BUTTON_SECONDARY) { this._owner.setPopup(false); return Clutter.EVENT_STOP; }
        if (b !== Clutter.BUTTON_PRIMARY) return Clutter.EVENT_PROPAGATE;
        const [sx, sy] = event.get_coords();
        this._drag = {dx: sx - this.x - POP_PAD, dy: sy - this.y - POP_PAD};
        this._grab = global.stage.grab(this);
        setCursor('MOVE');
        this._glass(true);
        return Clutter.EVENT_STOP;
    }

    vfunc_motion_event(event) {
        if (!this._drag) return Clutter.EVENT_PROPAGATE;
        const [sx, sy] = event.get_coords();
        this._drag.to = [sx - this._drag.dx, sy - this._drag.dy];
        // follow the pointer once per frame, not once per motion event
        if (!this._drag.later) {
            this._drag.later = global.compositor.get_laters().add(Meta.LaterType.BEFORE_REDRAW, () => {
                if (this._drag) {
                    this._drag.later = 0;
                    this._place(...this._drag.to);
                    // repaint the whole screen while dragging, so no edge of
                    // the old spot is left behind
                    global.stage.queue_redraw();
                }
                return GLib.SOURCE_REMOVE;
            });
        }
        return Clutter.EVENT_STOP;
    }

    vfunc_button_release_event(event) {
        dbg(`popup release ${event.get_button()} drag=${!!this._drag}`);
        if (!this._drag || event.get_button() !== Clutter.BUTTON_PRIMARY) return Clutter.EVENT_PROPAGATE;
        this._endDrag();
        this._savePos();
        return Clutter.EVENT_STOP;
    }

    _endDrag() {
        if (this._drag?.later) global.compositor.get_laters().remove(this._drag.later);
        if (this._drag?.to) this._place(...this._drag.to);
        if (this._drag) global.stage.queue_redraw();
        this._drag = null;
        this._grab?.dismiss();
        this._grab = null;
        setCursor('DEFAULT');
        this._glass(this.hover);
    }

    // the 'destroy' signal also fires when the shell tears the stage down
    // from C on logout, which skips a JS destroy() override
    _onDestroy() {
        this._gone = true;
        if (this._drag) this._endDrag();
        // the layout manager drops its chrome entry on 'destroy' by itself
    }
});

const LyricsButton = GObject.registerClass(
class LyricsButton extends PanelMenu.Button {
    _init() {
        super._init(0.0, 'Lyrics Line', false);
        this.add_style_class_name('lyrics-line-button');

        this._label = new St.Label({
            style_class: 'lyrics-line-label',
            y_align: Clutter.ActorAlign.CENTER,
            text: '',
        });
        this._label.clutter_text.ellipsize = Pango.EllipsizeMode.END;
        this._icon = new St.Icon({
            icon_name: 'format-justify-center-symbolic',
            style_class: 'system-status-icon lyrics-line-icon',
        });
        const box = new St.BoxLayout({style_class: 'panel-status-menu-box'});
        box.add_child(this._icon);
        box.add_child(this._label);
        this.add_child(box);

        this._buildMenu();

        this._players = new Map();
        this._player = null;
        this._lyr = {source: '', synced: false, lines: [], offset: 0};
        this._lyrFor = '';
        this._fetchFor = '';
        this._cur = -2;
        this._anchor = null;           // {pos, at}: player position read at monotonic time
        this._lineTimer = 0;
        this._driftTimer = 0;
        this._debounce = 0;
        this._cancel = new Gio.Cancellable();
        this.visible = false;

        this._bus = Gio.DBus.session;
        this._nameSub = this._bus.signal_subscribe('org.freedesktop.DBus', 'org.freedesktop.DBus',
            'NameOwnerChanged', '/org/freedesktop/DBus', null, Gio.DBusSignalFlags.NONE,
            (_c, _s, _p, _i, _sig, params) => {
                const [name, , owner] = params.deepUnpack();
                if (!name.startsWith(MPRIS_PREFIX)) return;
                if (owner) this._addPlayer(name); else this._removePlayer(name);
            });
        this._bus.call('org.freedesktop.DBus', '/org/freedesktop/DBus', 'org.freedesktop.DBus',
            'ListNames', null, null, Gio.DBusCallFlags.NONE, 2000, null, (conn, res) => {
                try {
                    const [names] = conn.call_finish(res).deepUnpack();
                    names.filter(n => n.startsWith(MPRIS_PREFIX)).forEach(n => this._addPlayer(n));
                } catch (e) { logError(e, 'lyrics-line'); }
            });

        this._popOpen = false;
        this._pop = new LyricsPopup(this);
        this.connect('destroy', () => this._teardown());
        // right-click on the lyric line: the floating popup. PanelMenu.Button's
        // own click gesture takes any button in GNOME 50, so limit it to the
        // left one (the dropdown); otherwise it wins the right-click too.
        this._clickGesture?.set_required_button?.(Clutter.BUTTON_PRIMARY);
        this._rightClick = new Clutter.ClickGesture({
            required_button: Clutter.BUTTON_SECONDARY,
            recognize_on_press: true,
        });
        this._rightClick.connect('recognize', () => {
            dbg('right-click');
            if (this._lyr.synced) this.setPopup(!this._popOpen);
        });
        this.add_action(this._rightClick);
        if (DEBUG) {
            this.connect('captured-event', (_a, ev) => {
                const t = ev.type();
                if (t === Clutter.EventType.BUTTON_PRESS || t === Clutter.EventType.BUTTON_RELEASE)
                    dbg(`captured ${t === Clutter.EventType.BUTTON_PRESS ? 'press' : 'release'} button ${ev.get_button()}`);
                return Clutter.EVENT_PROPAGATE;
            });
            this.menu.connect('open-state-changed', (_m, o) => dbg(`menu ${o ? 'open' : 'closed'}`));
            this._stageDbg = global.stage.connect('captured-event', (_a, ev) => {
                if (ev.type() !== Clutter.EventType.BUTTON_PRESS) return Clutter.EVENT_PROPAGATE;
                const [x, y] = ev.get_coords();
                const hit = global.stage.get_actor_at_pos(Clutter.PickMode.REACTIVE, x, y);
                dbg(`stage press ${ev.get_button()} at ${Math.round(x)},${Math.round(y)} on ${hit?.constructor?.name}:${hit?.name ?? ''}:${hit?.style_class ?? ''} pop=${this._pop.x},${this._pop.y} ${this._pop.width}x${this._pop.height} vis=${this._pop.visible} mapped=${this._pop.mapped} parent=${this._pop.get_parent()?.name}`);
                return Clutter.EVENT_PROPAGATE;
            });
        }

        this.menu.connect('open-state-changed', (_m, open) => {
            if (open) { this._renderMenu(); this._center(false); }
        });
    }


    setPopup(open) {
        this._popOpen = open;
        dbg(`popup ${open ? 'open' : 'closed'}`);
        if (open && this.menu.isOpen) this.menu.close();
        this._update(true);
    }

    // ---------- menu ----------
    _buildMenu() {
        const section = new PopupMenu.PopupMenuSection();
        const root = new St.BoxLayout({vertical: true, style_class: 'lyrics-menu'});

        const head = new St.BoxLayout({style_class: 'lyrics-head'});
        const names = new St.BoxLayout({vertical: true, x_expand: true});
        this._mTitle = new St.Label({style_class: 'lyrics-title'});
        this._mArtist = new St.Label({style_class: 'lyrics-artist'});
        this._mTitle.clutter_text.ellipsize = Pango.EllipsizeMode.END;
        this._mArtist.clutter_text.ellipsize = Pango.EllipsizeMode.END;
        names.add_child(this._mTitle);
        names.add_child(this._mArtist);
        head.add_child(names);

        this._offsetBox = new St.BoxLayout({style_class: 'lyrics-offset', y_align: Clutter.ActorAlign.CENTER});
        const mk = (label, d) => {
            const b = new St.Button({label, style_class: 'button lyrics-offset-button', can_focus: true});
            b.connect('clicked', () => this._nudge(d));
            return b;
        };
        this._offsetLabel = new St.Label({style_class: 'lyrics-offset-label', y_align: Clutter.ActorAlign.CENTER});
        this._offsetBox.add_child(mk('−', -0.25));
        this._offsetBox.add_child(this._offsetLabel);
        this._offsetBox.add_child(mk('+', 0.25));
        head.add_child(this._offsetBox);
        this._tag = new St.Label({style_class: 'lyrics-tag', y_align: Clutter.ActorAlign.CENTER});
        head.add_child(this._tag);
        root.add_child(head);

        this._scroll = new St.ScrollView({
            style_class: 'lyrics-scroll',
            hscrollbar_policy: St.PolicyType.NEVER,
            vscrollbar_policy: St.PolicyType.AUTOMATIC,
            overlay_scrollbars: true,
        });
        this._list = new St.BoxLayout({vertical: true, style_class: 'lyrics-list'});
        if (this._scroll.set_child) this._scroll.set_child(this._list);
        else this._scroll.add_child(this._list);
        root.add_child(this._scroll);

        section.actor.add_child(root);
        this.menu.addMenuItem(section);
        this.menu.actor.add_style_class_name('lyrics-line-menu');
    }

    _renderMenu() {
        const p = this._player;
        this._mTitle.text = p ? p.meta.title : '';
        this._mArtist.text = p ? p.meta.artist : '';
        this._tag.text = `${this._lyr.synced ? 'SYNCED' : 'PLAIN'} · ${this._lyr.source || ''}`;
        this._offsetBox.visible = this._lyr.synced;
        this._showOffset();
        this._list.destroy_all_children();
        // two empty rows above and below let the first and last lines reach
        // the middle (padding on the list would shrink the visible window)
        const spacer = () => new St.Widget({style_class: this._lyr.synced ? 'lyrics-spacer' : 'lyrics-spacer-plain'});
        this._list.add_child(spacer());
        this._rows = this._lyr.lines.map((l, i) => {
            const row = new St.Button({
                style_class: 'lyrics-row',
                reactive: this._lyr.synced,
                can_focus: this._lyr.synced,
                x_expand: true,
            });
            const label = new St.Label({
                text: l.s || (this._lyr.synced ? '♪' : ' '),
                style_class: 'lyrics-row-label',
                x_expand: true,
                y_align: Clutter.ActorAlign.CENTER,
            });
            // one line per row, so the list shows exactly five rows
            label.clutter_text.ellipsize = Pango.EllipsizeMode.END;
            row.set_child(label);
            if (this._lyr.synced)
                row.connect('clicked', () => this._seekTo(l.t));
            this._list.add_child(row);
            return row;
        });
        this._list.add_child(spacer());
        this._paintRows();
    }

    _paintRows() {
        if (!this._rows) return;
        const synced = this._lyr.synced;
        this._rows.forEach((row, i) => {
            const d = this._cur < 0 ? 3 : Math.abs(i - this._cur);
            const current = synced && i === this._cur;
            if (current) row.add_style_pseudo_class('current');
            else row.remove_style_pseudo_class('current');
            // five lines show: the current one in full, its neighbours
            // fading with distance
            row.ease({
                opacity: !synced ? 255 : [255, 150, 70][d] ?? 30,
                duration: 250,
                mode: Clutter.AnimationMode.EASE_OUT_QUAD,
            });
        });
    }

    // keep the current line in the middle of the list
    _center(animate) {
        if (!this._lyr.synced || !this._rows || !this.menu.isOpen) return;
        const row = this._rows[Math.max(0, this._cur)];
        if (!row) return;
        const adj = this._scroll.vadjustment;
        const box = row.get_allocation_box();
        const target = Math.max(adj.lower, Math.min(adj.upper - adj.page_size,
            (box.y1 + box.y2) / 2 - adj.page_size / 2));
        if (animate) adj.ease(target, {duration: 350, mode: Clutter.AnimationMode.EASE_OUT_CUBIC});
        else adj.value = target;
    }

    _showOffset() {
        const o = this._lyr.offset || 0;
        this._offsetLabel.text = `${o > 0 ? '+' : o < 0 ? '−' : '±'}${Math.abs(o).toFixed(2)} s`;
    }

    // ---------- players ----------
    _addPlayer(name) {
        if (this._players.has(name)) return;
        this._players.set(name, new Player(name, (p, why) => this._onPlayer(p, why)));
    }

    _removePlayer(name) {
        const p = this._players.get(name);
        if (!p) return;
        p.destroy();
        this._players.delete(name);
        this._pickPlayer();
    }

    // playing player first, otherwise the first one with a title
    _pickPlayer() {
        let best = null;
        for (const p of this._players.values()) {
            if (!p.meta.title) continue;
            if (p.playing) { best = p; break; }
            if (!best) best = p;
        }
        const changed = best !== this._player;
        this._player = best;
        this._onTrack();
        if (changed) this._resync();
    }

    _onPlayer(p, why) {
        if (why === 'props') {
            this._pickPlayer();
            if (p === this._player) this._resync();
        } else if (why === 'seeked' && p === this._player) {
            this._resync();
        }
    }

    _trackId() {
        const p = this._player;
        return p && p.meta.title ? `${p.meta.title}\n${p.meta.artist}` : '';
    }

    _onTrack() {
        const id = this._trackId();
        if (id === this._seenTrack) return;
        this._seenTrack = id;
        this._cur = -2;
        this._update();
        if (this._debounce) GLib.source_remove(this._debounce);
        // browsers send title, artist and length one after another
        this._debounce = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 700, () => {
            this._debounce = 0;
            this._fetch();
            return GLib.SOURCE_REMOVE;
        });
    }

    // ---------- lyrics ----------
    _hasLyrics() {
        return this._lyrFor !== '' && this._lyrFor === this._trackId() && this._lyr.lines.length > 0;
    }

    _run(argv, cb) {
        try {
            const proc = Gio.Subprocess.new(['python3', ...argv],
                Gio.SubprocessFlags.STDOUT_PIPE | Gio.SubprocessFlags.STDERR_SILENCE);
            proc.communicate_utf8_async(null, this._cancel, (pr, res) => {
                let out = '';
                try { [, out] = pr.communicate_utf8_finish(res); } catch (e) { /* cancelled */ }
                if (cb) cb(out ?? '');
            });
        } catch (e) {
            logError(e, 'lyrics-line');
            if (cb) cb('');
        }
    }

    _fetch() {
        const id = this._trackId();
        if (!id || this._fetching) return;
        const m = this._player.meta;
        this._fetching = true;
        this._fetchFor = id;
        this._run([SCRIPT, 'get', m.title, m.artist || '', m.album || '',
            String(Math.round(m.length || 0))], out => {
            this._fetching = false;
            if (this._cancel.is_cancelled()) return;
            let r = {source: '', synced: false, lines: [], offset: 0};
            try { r = JSON.parse(out); } catch (e) { /* none */ }
            this._lyr = r;
            this._lyrFor = this._fetchFor;
            dbg(`fetched ${r.source || 'none'} synced=${r.synced} lines=${r.lines.length}`);
            GLib.timeout_add(GLib.PRIORITY_DEFAULT, 500, () => {
                const [bx, by] = this.get_transformed_position();
                dbg(`button at ${Math.round(bx)},${Math.round(by)} ${Math.round(this.width)}x${Math.round(this.height)} visible=${this.visible}`);
                return GLib.SOURCE_REMOVE;
            });
            if (DEBUG === 'popup' && r.synced && !this._openedOnce) {
                this._openedOnce = true;
                this.setPopup(true);
                dbg(`popup at ${this._pop.x},${this._pop.y} visible=${this._pop.visible} now="${this._pop._now.text}" next="${this._pop._next.text}"`);
            }
            if (DEBUG === 'open' && r.lines.length && !this._openedOnce) {
                this._openedOnce = true;
                GLib.timeout_add(GLib.PRIORITY_DEFAULT, 300, () => { this.menu.open(); dbg(`menu open rows=${this._rows?.length}`); return GLib.SOURCE_REMOVE; });
            }
            if (this._fetchFor !== this._trackId()) { this._fetch(); return; }
            this._cur = -2;
            if (this.menu.isOpen) this._renderMenu();
            this._resync();
        });
    }

    _nudge(d) {
        const r = Object.assign({}, this._lyr);
        r.offset = Math.round(((r.offset || 0) + d) * 100) / 100;
        this._lyr = r;
        this._showOffset();
        const m = this._player.meta;
        this._run([SCRIPT, 'offset', m.title, m.artist || '', String(r.offset)], null);
        this._schedule();
    }

    _seekTo(t) {
        if (!this._player) return;
        this._player.setPosition(Math.max(0, t - (this._lyr.offset || 0) + 0.05));
        // the Seeked signal re-syncs
    }

    // ---------- timing ----------
    _estimate() {
        if (!this._anchor) return null;
        const {pos, at} = this._anchor;
        return pos + (this._player?.playing ? (GLib.get_monotonic_time() - at) / 1e6 : 0);
    }

    // read the real position, then schedule from it
    _resync() {
        this._clearTimers();
        const p = this._player;
        if (!p || !this._hasLyrics() || !this._lyr.synced) { this._update(); return; }
        p.getPosition((pos, at) => {
            if (p !== this._player) return;
            dbg(`position ${pos?.toFixed(2)} ${p.status}`);
            this._anchor = pos === null ? null : {pos, at};
            this._schedule();
            if (p.playing && !this._driftTimer) {
                this._driftTimer = GLib.timeout_add_seconds(GLib.PRIORITY_LOW, DRIFT_CHECK_S, () => {
                    this._driftTimer = 0;
                    this._resync();
                    return GLib.SOURCE_REMOVE;
                });
            }
        });
    }

    _schedule() {
        if (this._lineTimer) { GLib.source_remove(this._lineTimer); this._lineTimer = 0; }
        const L = this._lyr.lines;
        const est = this._estimate();
        if (est === null || !this._lyr.synced) { this._update(); return; }
        const t = est + (this._lyr.offset || 0);
        let lo = 0, hi = L.length - 1, i = -1;
        while (lo <= hi) {
            const m = (lo + hi) >> 1;
            if (L[m].t <= t) { i = m; lo = m + 1; } else hi = m - 1;
        }
        const moved = i !== this._cur;
        this._cur = i;
        this._update(moved);
        if (!this._player?.playing || i + 1 >= L.length) return;
        const ms = Math.max(40, Math.ceil((L[i + 1].t - t) * 1000) + 20);
        dbg(`next line in ${ms} ms`);
        this._lineTimer = GLib.timeout_add(GLib.PRIORITY_DEFAULT, ms, () => {
            this._lineTimer = 0;
            this._schedule();
            return GLib.SOURCE_REMOVE;
        });
    }

    _clearTimers() {
        if (this._lineTimer) { GLib.source_remove(this._lineTimer); this._lineTimer = 0; }
        if (this._driftTimer) { GLib.source_remove(this._driftTimer); this._driftTimer = 0; }
    }

    // ---------- top bar ----------
    _update(moved = false) {
        const has = this._hasLyrics();
        this.visible = has;
        const popUp = this._popOpen && has && this._lyr.synced;
        if (this._pop.visible !== popUp) {
            this._pop.visible = popUp;
            if (popUp) this._pop.opacity = 0;
            this._pop.ease({opacity: 255, duration: 200, mode: Clutter.AnimationMode.EASE_OUT_QUAD});
        }
        if (popUp) {
            const L = this._lyr.lines, c = this._cur;
            const line = i => (i >= 0 && i < L.length ? (L[i].s || '♪') : '');
            this._pop.setLines(line(c) || (this._player?.meta.title ?? ''), line(c + 1),
                !!this._player?.playing, moved);
        }
        if (!has) {
            if (this.menu.isOpen) this.menu.close();
            return;
        }
        const synced = this._lyr.synced;
        let text = '';
        if (popUp) {
            // the lyrics are in the popup: the top bar shows the song instead
            text = this._player?.meta.title ?? '';
        } else if (synced) {
            const l = this._lyr.lines[this._cur];
            text = l ? (l.s || '♪') : '♪';
        }
        this._icon.visible = !synced;          // plain lyrics: just an icon to open them
        this._label.visible = synced;
        this._label.remove_style_class_name('paused');
        if (!this._player?.playing) this._label.add_style_class_name('paused');
        if (text !== this._label.text) {
            dbg(`line ${this._cur}: ${text}${this._player?.playing ? '' : ' (paused)'}`);
            this._label.text = text;
            if (moved && !popUp) {
                this._label.opacity = 0;
                this._label.translation_y = 4;
                this._label.ease({opacity: 255, translation_y: 0, duration: 200,
                    mode: Clutter.AnimationMode.EASE_OUT_QUAD});
            }
        }
        if (this.menu.isOpen && moved) { this._paintRows(); this._center(true); }
    }

    // runs on the 'destroy' signal, so it also happens when the shell
    // destroys the panel from C on logout (a JS destroy() override would not)
    _teardown() {
        this._cancel.cancel();
        this._clearTimers();
        if (this._stageDbg) global.stage.disconnect(this._stageDbg);
        this._stageDbg = 0;
        if (!this._pop._gone) this._pop.destroy();
        if (this._debounce) { GLib.source_remove(this._debounce); this._debounce = 0; }
        if (this._nameSub) this._bus.signal_unsubscribe(this._nameSub);
        this._nameSub = 0;
        for (const p of this._players.values()) p.destroy();
        this._players.clear();
        this._player = null;
    }
});

export default class LyricsLineExtension extends Extension {
    enable() {
        this._button = new LyricsButton();
        // left box, just after the Now Playing Card's title (it sits at index 1)
        Main.panel.addToStatusArea(this.uuid, this._button, 2, 'left');
    }

    disable() {
        this._button?.destroy();
        this._button = null;
    }
}
