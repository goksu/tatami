//! Floating layouts, one per unordered set of physical displays.
const std = @import("std");
const engine = @import("engine.zig");
const state = @import("state.zig");
const Rect = @import("geometry.zig").Rect;
const Text = @import("stdx.zig").Text;

pub fn eligible(window: *const engine.Window) bool {
    return window.id != 0 and window.mode == .floating and window.kind == .standard and
        !window.ignored and !window.sticky and window.tab_of == 0 and !window.rule_placed;
}

fn hash(bytes: []const u8) u64 {
    return std.hash.Wyhash.hash(0, bytes);
}

pub fn app_key(app: *const engine.App) u64 {
    return hash(if (app.bundle_len > 0) app.bundle_slice() else app.name_slice());
}

const command = @import("command.zig");
const Grid = command.Grid;

pub fn cell(area: Rect, g: Grid) Rect {
    return area.grid(g.rows, g.cols, g.x, g.y, g.w, g.h);
}

pub fn tile(area: Rect, frame: Rect) ?Grid {
    inline for (.{
        "1:1:0:0:1:1", "1:2:0:0:1:1", "1:2:1:0:1:1", "2:1:0:0:1:1", "2:1:0:1:1:1",
        "2:2:0:0:1:1", "2:2:1:0:1:1", "2:2:0:1:1:1", "2:2:1:1:1:1", "1:3:0:0:1:1",
        "1:3:1:0:1:1", "1:3:2:0:1:1", "1:3:0:0:2:1", "1:6:1:0:4:1", "1:3:1:0:2:1",
    }) |spec| {
        const g = comptime command.parse_grid(spec) catch unreachable;
        if (cell(area, g).eql(frame)) return g;
    }
    return null;
}

pub const Tiles = struct {
    entries: [engine.apps_max]struct { app: u64, grid: Grid } = undefined,
    count: usize = 0,

    pub fn take(tiles: *Tiles, app: u64) ?Grid {
        for (tiles.entries[0..tiles.count], 0..) |entry, i| {
            if (entry.app != app) continue;
            tiles.count -= 1;
            tiles.entries[i] = tiles.entries[tiles.count];
            return entry.grid;
        }
        return null;
    }

    pub fn put(tiles: *Tiles, app: u64, grid: Grid) void {
        _ = tiles.take(app);
        if (tiles.count == tiles.entries.len) return;
        tiles.entries[tiles.count] = .{ .app = app, .grid = grid };
        tiles.count += 1;
    }
};

const Slot = struct {
    id: u32,
    pid: i32,
    app: u64,
    title: u64,
    display: u32,
    area: Rect,
    frame: Rect,

    fn scale(value: i64, old: i32, new: i32) i32 {
        const bounded = std.math.clamp(value, 0, @as(i64, old));
        return @intCast(@divTrunc(bounded * new + @divTrunc(old, 2), old));
    }

    pub fn project(slot: Slot, area: Rect) ?Rect {
        if (area.w <= 0 or area.h <= 0) return null;
        const old = slot.area;
        const frame = slot.frame;
        if (old.eql(area)) return frame;
        if (tile(old, frame)) |g| return cell(area, g);
        const w = @max(1, scale(frame.w, old.w, area.w));
        const h = @max(1, scale(frame.h, old.h, area.h));
        const x = scale(@as(i64, frame.x) - old.x, old.w, area.w);
        const y = scale(@as(i64, frame.y) - old.y, old.h, area.h);
        return Rect.init(area.x + @min(area.w - w, x), area.y + @min(area.h - h, y), w, h);
    }
};

pub const Profile = struct {
    slots: [engine.windows_max]Slot = undefined,
    count: usize = 0,

    pub fn capture(profile: *Profile, wm: *const engine.Engine) void {
        profile.count = 0;
        for (&wm.windows) |*window| {
            if (!eligible(window) or !wm.workspace_visible(window.workspace)) continue;
            const monitor = wm.monitors[wm.workspace_monitor(window.workspace)];
            if (!monitor.visible.valid_memory() or !window.float_rect.valid_memory()) continue;
            profile.slots[profile.count] = .{
                .id = window.id,
                .pid = window.pid,
                .app = app_key(&wm.apps[window.app]),
                .title = hash(window.title_slice()),
                .display = monitor.display,
                .area = monitor.visible,
                .frame = window.float_rect,
            };
            profile.count += 1;
        }
    }

    pub fn find(profile: *const Profile, window: *const engine.Window) ?Slot {
        for (profile.slots[0..profile.count]) |slot| {
            if (slot.id == window.id and slot.pid == window.pid) return slot;
        }
        return null;
    }

    // A live process can open a replacement with the same title as a closed window.
    // Only use titles across launches, and only for a one-to-one match.
    fn relaunched(profile: *const Profile, wm: *const engine.Engine, window: *const engine.Window, app: u64) ?Slot {
        if (window.title_len == 0) return null;
        const title = hash(window.title_slice());
        var candidate: ?Slot = null;
        for (profile.slots[0..profile.count]) |slot| {
            if (slot.app != app or slot.title != title) continue;
            if (candidate != null or slot.pid == window.pid) return null;
            candidate = slot;
        }
        const slot = candidate orelse return null;
        for (&wm.apps) |*running| {
            if (running.pid == slot.pid) return null;
        }
        for (&wm.windows) |*other| {
            if (other.id == window.id or !eligible(other)) continue;
            if (app_key(&wm.apps[other.app]) == app and hash(other.title_slice()) == title) return null;
        }
        return slot;
    }

    pub fn match(profile: *const Profile, wm: *const engine.Engine, window: *const engine.Window) ?Slot {
        const app = app_key(&wm.apps[window.app]);
        if (profile.find(window)) |slot| {
            if (slot.app == app) return slot;
        }
        return profile.relaunched(wm, window, app);
    }

    pub fn print(profile: *const Profile, text: *Text) void {
        text.print("tatami-profile 1 {d}\n", .{profile.count});
        for (profile.slots[0..profile.count]) |slot| state.record_print(text, "slot", slot);
    }

    pub fn parse(profile: *Profile, bytes: []const u8) bool {
        profile.count = 0;
        var lines = std.mem.splitScalar(u8, bytes, '\n');
        const header = lines.next() orelse return false;
        const prefix = "tatami-profile 1 ";
        if (!std.mem.startsWith(u8, header, prefix)) return false;
        const count = std.fmt.parseInt(usize, header[prefix.len..], 10) catch return false;
        if (count > profile.slots.len) return false;
        for (profile.slots[0..count]) |*slot| {
            var fields = std.mem.splitScalar(u8, lines.next() orelse return false, ' ');
            if (!std.mem.eql(u8, fields.next() orelse return false, "slot")) return false;
            slot.* = state.record_parse(Slot, &fields) orelse return false;
            if (slot.id == 0 or slot.pid <= 0 or slot.display == 0 or
                !Rect.valid_memory(slot.area) or !Rect.valid_memory(slot.frame)) return false;
        }
        if ((lines.next() orelse return false).len != 0 or lines.next() != null) return false;
        profile.count = count;
        return true;
    }
};

pub fn filename(text: *Text, monitors: []const engine.MonitorInfo) void {
    var ids: [engine.monitors_max]u32 = undefined;
    for (monitors, 0..) |m, i| ids[i] = m.display;
    std.mem.sort(u32, ids[0..monitors.len], {}, std.sort.asc(u32));
    text.append("layout");
    for (ids[0..monitors.len]) |id| text.print("-{d}", .{id});
    text.append(".profile");
}

const testing = std.testing;
const Config = @import("config.zig").Config;

fn screen(id: u32, x: i32, width: i32, main: bool) engine.MonitorInfo {
    const area = Rect.init(x, 30, width, 1000);
    return .{ .display = id, .frame = area, .visible = area, .main = main };
}

fn appear(wm: *engine.Engine, id: u32, title: []const u8, frame: Rect) void {
    appear_for(wm, 1, id, title, frame, 0);
}

fn appear_for(wm: *engine.Engine, pid: i32, id: u32, title: []const u8, frame: Rect, tab_of: u32) void {
    _ = wm.step(.{ .window_appeared = .{
        .id = id,
        .pid = pid,
        .tab_of = tab_of,
        .title = title,
        .frame = frame,
        .kind = .standard,
        .resizable = true,
        .adopted = true,
    } }, 0);
}

test "independent floating layouts survive docking, switching desks, sleep and changes of scale" {
    var wm: engine.Engine = undefined;
    var config: Config = undefined;
    var bytes: [@import("state.zig").bytes_max]u8 = undefined;
    var text = Text.init(&bytes);
    try testing.expect(config.load("display-profiles on", &text));
    wm.init(&config);
    const laptop = screen(1, 0, 1600, true);
    const home = screen(2, 1600, 2560, false);
    const office = screen(3, 1600, 2560, false);
    const empty: Profile = .{};
    _ = wm.step(.{ .monitors_changed = &.{laptop} }, 0);
    const left = Rect.init(0, 30, 800, 1000);
    const right = Rect.init(800, 30, 800, 1000);
    appear(&wm, 1, "a", left);
    appear(&wm, 2, "b", right);
    var mobile: Profile = .{};
    mobile.capture(&wm);
    try testing.expectEqual(2, mobile.count);
    _ = wm.step(.{ .display_layout = .{ .monitors = &.{ laptop, home }, .saved = &empty, .previous = &mobile } }, 0);
    const moved = Rect.init(2880, 30, 1280, 1000);
    _ = wm.step(.{ .window_frame_changed = .{ .id = 2, .frame = moved, .by_user = true } }, 0);
    _ = wm.step(.{ .window_focused = 2 }, 0);
    var desk: Profile = .{};
    desk.capture(&wm);
    desk.print(&text);
    var restored: Profile = .{};
    try testing.expect(!restored.parse(text.slice()[0 .. text.len - 1]));
    try testing.expect(restored.parse(text.slice()));
    _ = wm.step(.{ .display_layout = .{ .monitors = &.{laptop}, .saved = &mobile, .previous = &desk } }, 0);
    try testing.expectEqual(left, wm.window_find(1).?.desired);
    try testing.expectEqual(right, wm.window_find(2).?.desired);
    _ = wm.step(.{ .display_layout = .{ .monitors = &.{ office, laptop }, .saved = &empty, .previous = &mobile } }, 0);
    try testing.expectEqual(right, wm.window_find(2).?.desired);
    var work: Profile = .{};
    work.capture(&wm);
    _ = wm.step(.{ .display_layout = .{ .monitors = &.{ home, laptop }, .saved = &restored, .previous = &work } }, 0);
    try testing.expectEqual(moved, wm.window_find(2).?.desired);
    _ = wm.step(.{ .monitors_changed = &.{} }, 0);
    _ = wm.step(.{ .display_layout = .{ .monitors = &.{ laptop, screen(2, -3000, 3000, false) }, .saved = &restored, .previous = &desk } }, 0);
    const scaled = Rect.init(-1500, 30, 1500, 1000);
    try testing.expectEqual(scaled, wm.window_find(2).?.desired);
    _ = wm.step(.{ .window_frame_changed = .{ .id = 2, .frame = left, .by_user = false, .display_change = true } }, 0);
    try testing.expectEqual(scaled, wm.window_find(2).?.desired);
    _ = wm.step(.{ .display_layout = .{ .monitors = &.{screen(3, 0, 2560, true)}, .saved = &empty, .previous = &desk } }, 0);
    try testing.expectEqual(Rect.init(0, 30, 1280, 1000), wm.window_find(1).?.desired);
    try testing.expectEqual(Rect.init(1280, 30, 1280, 1000), wm.window_find(2).?.desired);
    wm.init(&config);
    _ = wm.step(.{ .monitors_changed = &.{ laptop, home } }, 0);
    _ = wm.step(.{ .adoption = .begin }, 0);
    appear_for(&wm, 2, 8, "b", left, 0);
    appear_for(&wm, 2, 9, "a", right, 0);
    _ = wm.step(.{ .display_layout = .{ .saved = &restored } }, 0);
    _ = wm.step(.{ .adoption = .end }, 0);
    try testing.expectEqual(moved, wm.window_find(8).?.desired);
    try testing.expectEqual(left, wm.window_find(9).?.desired);
}

test "profile keys ignore resolution and ordering but distinguish identical sized displays" {
    var buf: [128]u8 = undefined;
    var text = Text.init(&buf);
    filename(&text, &.{ screen(4, 0, 2560, true), screen(1, 2560, 1600, false) });
    try testing.expectEqualStrings("layout-1-4.profile", text.slice());
    text = Text.init(&buf);
    filename(&text, &.{ screen(1, 0, 1600, true), screen(4, 1600, 3000, false) });
    try testing.expectEqualStrings("layout-1-4.profile", text.slice());
    text = Text.init(&buf);
    filename(&text, &.{ screen(1, 0, 1600, true), screen(5, 1600, 3000, false) });
    try testing.expectEqualStrings("layout-1-5.profile", text.slice());
}

test "profile windows stay independent through tab hints, focus and reversed discovery" {
    var wm: engine.Engine = undefined;
    var config: Config = undefined;
    config.init();
    config.display_profiles = true;
    wm.init(&config);
    const display = screen(1, 0, 1600, true);
    const left = Rect.init(0, 30, 800, 1000);
    const right = Rect.init(800, 30, 800, 1000);
    _ = wm.step(.{ .monitors_changed = &.{display} }, 0);
    appear(&wm, 1, "same", left);
    appear_for(&wm, 1, 2, "same", left, 1);
    _ = wm.step(.{ .window_tab_changed = .{ .id = 1, .tab_of = 2 } }, 0);
    _ = wm.step(.{ .window_frame_changed = .{ .id = 2, .frame = right, .by_user = true } }, 0);
    for ([_]u32{ 1, 2, 1, 2 }) |id| {
        const effects = wm.step(.{ .window_focused = id }, 0);
        for (effects) |effect| try testing.expect(effect != .set_frame);
        try testing.expectEqual(0, wm.window_find(id).?.tab_of);
        try testing.expectEqual(left, wm.window_find(1).?.desired);
        try testing.expectEqual(right, wm.window_find(2).?.desired);
    }
    var saved: Profile = .{};
    saved.capture(&wm);
    try testing.expectEqual(2, saved.count);
    wm.init(&config);
    _ = wm.step(.{ .monitors_changed = &.{display} }, 0);
    appear(&wm, 2, "changed", left);
    appear(&wm, 1, "changed", right);
    _ = wm.step(.{ .display_layout = .{ .saved = &saved } }, 0);
    try testing.expectEqual(left, wm.window_find(1).?.desired);
    try testing.expectEqual(right, wm.window_find(2).?.desired);
    _ = wm.step(.{ .window_destroyed = 1 }, 0);
    try testing.expectEqual(right, wm.window_find(2).?.desired);
}

test "profile restore leaves duplicate titles and new windows in the same process alone" {
    var wm: engine.Engine = undefined;
    var config: Config = undefined;
    config.init();
    config.display_profiles = true;
    wm.init(&config);
    const display = screen(1, 0, 1600, true);
    const left = Rect.init(0, 30, 800, 1000);
    const right = Rect.init(800, 30, 800, 1000);
    _ = wm.step(.{ .monitors_changed = &.{display} }, 0);
    appear(&wm, 1, "same", left);
    appear(&wm, 2, "same", right);
    appear(&wm, 3, "unique", left);
    var saved: Profile = .{};
    saved.capture(&wm);
    _ = wm.step(.{ .window_destroyed = 3 }, 0);
    appear(&wm, 4, "unique", right);
    try testing.expect(saved.match(&wm, wm.window_find(4).?) == null);
    wm.init(&config);
    _ = wm.step(.{ .monitors_changed = &.{display} }, 0);
    appear_for(&wm, 2, 5, "same", right, 0);
    appear_for(&wm, 2, 6, "unique", right, 0);
    appear_for(&wm, 2, 7, "unique", right, 0);
    appear_for(&wm, 2, 8, "unrelated", right, 0);
    for ([_]u32{ 5, 6, 7, 8 }) |id| {
        try testing.expect(saved.match(&wm, wm.window_find(id).?) == null);
    }
}

test "old tab groups split without moving the windows on reload and restart" {
    var wm: engine.Engine = undefined;
    var config: Config = undefined;
    config.init();
    wm.init(&config);
    const left = Rect.init(0, 30, 800, 1000);
    const right = Rect.init(800, 30, 800, 1000);
    const displays = [_]engine.MonitorInfo{ screen(1, 0, 1600, true), screen(2, 1600, 2560, false) };
    _ = wm.step(.{ .monitors_changed = &displays }, 0);
    appear(&wm, 1, "same", left);
    appear_for(&wm, 1, 2, "same", right, 1);
    try testing.expectEqual(1, wm.window_find(2).?.tab_of);
    var memory: [engine.windows_max]engine.WindowMemory = undefined;
    const count = wm.windows_remember(&memory);
    config.display_profiles = true;
    wm.config_replace(&config);
    _ = wm.step(.{ .window_focused = 2 }, 0);
    try testing.expectEqual(0, wm.window_find(2).?.tab_of);
    try testing.expectEqual(right, wm.window_find(2).?.desired);

    wm.init(&config);
    _ = wm.step(.{ .monitors_changed = &displays }, 0);
    _ = wm.step(.{ .windows_remembered = memory[0..count] }, 0);
    _ = wm.step(.{ .adoption = .begin }, 0);
    const external = Rect.init(1600, 30, 1280, 1000);
    appear_for(&wm, 1, 2, "same", external, 1);
    _ = wm.step(.{ .adoption = .end }, 0);
    try testing.expectEqual(0, wm.window_find(2).?.tab_of);
    try testing.expectEqual(external, wm.window_find(2).?.desired);
    try testing.expectEqual(1, wm.workspace_monitor(wm.window_find(2).?.workspace));
}

test "a single window reopens on its grid across displays and title changes" {
    var wm: engine.Engine = undefined;
    var config: Config = undefined;
    config.init();
    config.display_profiles = true;
    wm.init(&config);
    _ = wm.step(.{ .monitors_changed = &.{screen(1, -441, 2560, true)} }, 0);
    _ = wm.step(.{ .app_launched = .{ .pid = 1, .name = "Slack", .bundle = "test.slack" } }, 0);
    appear(&wm, 1, "old", Rect.init(-441, 30, 1280, 1000));
    _ = wm.step(.{ .app_terminated = 1 }, 0);
    var buf: [state.bytes_max]u8 = undefined;
    var text = Text.init(&buf);
    state.print(&text, &wm);
    var saved: state.State = .{};
    state.parse(text.slice(), &saved);
    wm.init(&config);
    wm.tiles = saved.tiles;
    _ = wm.step(.{ .monitors_changed = &.{screen(2, 0, 1728, true)} }, 0);
    _ = wm.step(.{ .app_launched = .{ .pid = 2, .name = "Slack", .bundle = "test.slack" } }, 0);
    const wide = Rect.init(0, 30, 1280, 1000);
    _ = wm.step(.{ .window_appeared = .{ .id = 2, .pid = 2, .title = "new", .frame = wide, .kind = .standard, .resizable = true } }, 0);
    try testing.expectEqual(Rect.init(0, 30, 864, 1000), wm.window_find(2).?.desired);
    appear_for(&wm, 2, 3, "new", wide, 0);
    try testing.expectEqual(wide, wm.window_find(3).?.desired);
    _ = wm.step(.{ .app_terminated = 2 }, 0);
    try testing.expectEqual(0, wm.tiles.count);
}

test "native grid sizes a new Slack window and respects the display macOS restored before any frame write" {
    var wm: engine.Engine = undefined;
    var config: Config = undefined;
    var buf: [512]u8 = undefined;
    var text = Text.init(&buf);
    try testing.expect(config.load(
        \\display-profiles on
        \\rule bundle="com.tinyspeck.slackmacgap" : native-grid 1:2:0:0:1:1
    , &text));
    wm.init(&config);
    const laptop = screen(1, 0, 1728, true);
    const area = Rect.init(-441, -1410, 2560, 1410);
    const home: engine.MonitorInfo = .{ .display = 2, .frame = area, .visible = area, .main = false };
    _ = wm.step(.{ .monitors_changed = &.{laptop} }, 0);
    _ = wm.step(.{ .app_launched = .{ .pid = 1, .name = "Slack", .bundle = "com.tinyspeck.slackmacgap" } }, 0);
    const wide = Rect.init(0, 30, 984, 1000);
    _ = wm.step(.{ .window_appeared = .{ .id = 1, .pid = 1, .title = "Threads", .frame = wide, .kind = .standard, .resizable = true } }, 0);
    const half = Rect.init(0, 30, 864, 1000);
    try testing.expectEqual(half, wm.window_find(1).?.desired);
    appear_for(&wm, 2, 2, "unrelated", wide, 0);
    var laptop_layout: Profile = .{};
    laptop_layout.capture(&wm);
    const external = Rect.init(-441, -1410, 1280, 1410);
    const effects = wm.step(.{ .display_layout = .{
        .monitors = &.{ laptop, home },
        .saved = &laptop_layout,
        .previous = &laptop_layout,
        .native = &.{.{ .id = 1, .frame = Rect.init(-441, -1410, 984, 1000) }},
    } }, 0);
    for (effects) |effect| switch (effect) {
        .set_frame => |set| if (set.id == 1) try testing.expectEqual(external, set.frame),
        .focus_window => return error.UnexpectedFocus,
        else => {},
    };
    try testing.expectEqual(external, wm.window_find(1).?.desired);
    try testing.expectEqual(wide, wm.window_find(2).?.desired);
    var home_layout: Profile = .{};
    home_layout.capture(&wm);
    _ = wm.step(.{ .display_layout = .{
        .monitors = &.{laptop},
        .saved = &laptop_layout,
        .previous = &home_layout,
        .native = &.{.{ .id = 1, .frame = wide }},
    } }, 0);
    try testing.expectEqual(half, wm.window_find(1).?.desired);
}
