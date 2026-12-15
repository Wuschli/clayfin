// SPDX-License-Identifier: GPL-3.0-or-later
//! Finds out what the mouse points at. While an element is declared, `spot`
//! makes it clickable; the latest one is on top of the others.
const std = @import("std");
const c = @import("c");
const ui = @import("ui.zig");

pub const Target = union(enum) {
    /// A cover or library on the start page.
    card: struct { row: usize, item: usize },
    /// Scrolls a row of the start page.
    shift: struct { row: usize, forward: bool },
    search,
    /// The picture of the profile on the start page.
    profiles,
    /// On the page "Who is watching?"; after the profiles, the card that adds one.
    profile: usize,
    back,
    retry,
    /// In a list or the search results.
    item: usize,
    /// On the on-screen keyboard.
    key: struct { row: usize, column: usize },
    field,
    /// In the context menu.
    entry: usize,
    /// Controls of the video.
    button: usize,
    bar,
    /// Above the bar: skips an intro or the credits.
    offer: usize,
    /// In the audio or subtitle menu.
    track: usize,
    /// Does nothing, but covers what is below.
    panel,
    /// Everything around a menu.
    outside,
};
const Spot = struct { target: Target, margin: f32, clip: ?usize, box: c.Clay_BoundingBox = undefined };

/// Off with --tv: no cursor, and the mouse does nothing.
pub var enabled = true;
/// Was moved recently. Only then there is a cursor over a video.
pub var active = false;
/// In pixels.
pub var x: f32 = -1;
pub var y: f32 = -1;
/// The page changed since it was drawn, so a click could hit the wrong thing.
pub var stale = true;
var hover: ?Target = null;
var spots: [512]Spot = undefined;
var count: usize = 0;

/// Before the elements are declared.
pub fn begin() void {
    count = 0;
}

pub fn spot(d: *c.Clay_ElementDeclaration, target: Target) void {
    spotAround(d, target, 0);
}

/// Also reacts `margin` pixels around the element.
pub fn spotAround(d: *c.Clay_ElementDeclaration, target: Target, margin: f32) void {
    if (!enabled or count == spots.len) return;
    d.id = ui.id("spot", count);
    spots[count] = .{ .target = target, .margin = margin, .clip = ui.clip };
    count += 1;
}

/// After the layout. Returns true if the mouse points at something else now,
/// so the frame shows the wrong highlight.
pub fn end() bool {
    for (spots[0..count], 0..) |*s, i| s.box = c.Clay_GetElementData(ui.id("spot", i)).boundingBox;
    stale = false;
    return update();
}

/// Returns true if the mouse points at something else now.
pub fn moveTo(new_x: f32, new_y: f32) bool {
    x = new_x;
    y = new_y;
    return update();
}

fn update() bool {
    const old = hover;
    hover = null;
    for (spots[0..count]) |s| {
        if (inside(s.box, s.margin) and visible(s.clip)) hover = s.target;
    }
    return !std.meta.eql(old, hover);
}

fn inside(b: c.Clay_BoundingBox, margin: f32) bool {
    return x >= b.x - margin and x < b.x + b.width + margin and y >= b.y - margin and y < b.y + b.height + margin;
}

/// Not cut off where the mouse is.
fn visible(innermost: ?usize) bool {
    var clip = innermost;
    while (clip) |i| : (clip = ui.clip_parents[i]) {
        if (!inside(c.Clay_GetElementData(ui.clipId(i)).boundingBox, 0)) return false;
    }
    return true;
}

pub fn pointed() ?Target {
    return hover;
}

/// For highlighting an element.
pub fn over(what: Target) bool {
    return enabled and std.meta.eql(hover, @as(?Target, what));
}

/// Where the mouse is between the left (0) and right (1) end of an element.
pub fn fraction(what: Target) ?f64 {
    for (spots[0..count]) |s| {
        if (!std.meta.eql(s.target, what)) continue;
        return std.math.clamp((x - s.box.x) / @max(s.box.width, 1), 0, 1);
    }
    return null;
}
