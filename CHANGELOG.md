# Changelog

All notable changes to Easy Zoning are recorded here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the mod uses
[Semantic Versioning](https://semver.org/spec/v2.0.0.html). The mod's
`revision` in `mod.json` is MAJOR * 10000 + MINOR * 100 + PATCH.

## [Unreleased]

## [0.6.0] - 2026-12-31

### Added
- "Replace now" in the window of a residential, commercial or industrial
  zone removes the buildings in the zone that do not fit its type, finished
  ones included. They cannot be brought back. Buildings that fit a zone
  overlapping it, finished buildings where a No building zone overlaps it,
  and finished buildings under Historic Preservation stay. Up to 4
  buildings a second go, only while time is running; a line in the window
  says how many. Without pressing it, nothing changes.

## [0.5.0] - 2026-12-31

### Added
- Auto zone: the center can be anywhere, not only a junction. With no
  junction within 35 m, the place you click is the center and a straight
  cross splits the square, in line with the nearest road within 35 m. Its
  borders can run through the middle of buildings and lots. Near a junction,
  nothing changes.
- Auto zone: while you set the size, Ctrl rotates the four quarters by 90°
  and Shift swaps commercial and industrial. A note beside the cursor names
  the two keys. Press neither and the existing buildings choose, as before.
- A zone's type can be changed between residential, commercial and
  industrial in its window. Buildings finished before the change stay until
  the town rebuilds them; those under construction and later ones follow the
  new type. No building zones keep their type.

### Changed
- Auto zone: the hint says that a click sets the center, and that it snaps
  to a junction nearby; while you set the size, it names the two keys.

## [0.4.0] - 2026-12-29

### Changed
- Auto zone: a click on a road's bend or end no longer sets the center. The
  reason stays, and you can click a junction right away without canceling
  first.
- Auto zone: the snap button is grey while you place, as snapping to a
  junction is always on there. Its tooltip says when it can be used. It
  comes back as you left it.

## [0.3.0] - 2026-12-28

### Changed
- Adding a point with a double-click on an edge is easier. An edge is taken
  within the same distance on the screen (24 pixels) at any zoom and camera
  angle, and a mark shows where the point will be added.
- The added point goes on the edge, also with Snap on. Drag it to snap it to
  a junction or a road.
- A double-click a little off the edge no longer loses the selected zone.
- A click within 24 pixels of the selected zone's edge keeps that zone
  selected. To select the zone beside it, click farther in, or first
  right-click away from its points.

## [0.2.0] - 2026-12-27

### Changed
- Where residential, commercial and industrial zones overlap, buildings of
  each of those uses may stay, whichever zone was drawn last. Before, only the
  newest zone counted. No-build zones still always win.
- A zone drawn on top of another therefore no longer makes that spot, say,
  industrial only: change the shape of the zone below instead. Overlaps in
  the games you already have work the same way.

## [0.1.4] - 2026-12-27

### Changed
- The corners of a zone are easier to grab. The nearest corner lights up when
  the mouse comes near it, and a press takes the lit one: the mouse no longer
  has to be exactly on the square. The squares are larger, and after a zoom
  they return to their size on the screen when you next move the mouse.
- A corner no longer jumps to the mouse when you grab it, and a click on it
  that hardly moves leaves it where it is.
- A right-click deletes the lit corner anywhere on its square; beside the
  square of a lit corner it does nothing.
- New auto zones have fewer corners: along a straight street there are none
  between the places where borders meet or end, and in a curve only as many as
  keep the border on a street that is 7 m wide on each side of its middle.

### Fixed
- Over water the mouse was taken to be on the sea bed, so corners there could
  not be grabbed where they are drawn, and zones were drawn beside the mouse.
- While a corner is dragged, a square no longer stays where the corner was.

## [0.1.3] - 2026-12-24

### Added
- Texts in German, Dutch, Polish, Russian, French, Spanish, Italian, Brazilian
  Portuguese, Korean, Simplified Chinese and Traditional Chinese, beside
  English and Japanese. They are machine translations: please report what
  reads wrong.

### Fixed
- The red line that says why something could not be done now grows with the
  medium and large text sizes, as the other texts do.

## [0.1.2] - 2026-12-23

### Changed
- The steady cost of looking for buildings to remove hardly grows with the
  number of zones any more: each town that has zones is looked at about every
  24 seconds of game time, and only the buildings begun since the last look
  are examined.
- A building of the wrong use, or one in a no-build zone, that was begun after
  the zone was made (or last changed) is now removed even when it is finished
  by the time it is found, up to about half a minute later; where a town grows
  into a zone far from it, it can take some minutes. Finished buildings
  that stood there before the zone stay until the town rebuilds them, as before.

### Fixed
- Less work when the streets along large no-build zones that remove the lots
  in them are looked at again: its time no longer grows with the square of
  the number of streets.

## [0.1.1] - 2026-12-22

### Fixed
- Closing a polygon with a double-click no longer leaves a stray first point
  of the next polygon there.
- With the medium and large text sizes the window is wider, so Residential,
  Commercial, Industrial and No building are no longer cut off.

## [0.1.0] - 2026-12-22

### Added
- First release. An Easy Zoning button at the top left of the screen,
  next to the Data Layers button, opens the Easy Zoning window; while it is
  open the map switches to the Towns Layer and shows the zones' colours,
  and closing it brings back the view you had.
- Auto zone: click near a junction (within 35 m) to set the center, move
  the cursor to size a square (100 to 2000 m from the center to an edge,
  in steps of 50 m, starting at 300 m) and click again. The square turns
  with the road whose first stretch from the junction is longest.
  Residential, commercial and industrial zones are made from the buildings
  already there, two neighbouring quarters joined into one residential
  zone. One auto zone per town; a square with no commercial or no
  industrial building is refused with the reason. Right-click or Esc
  cancels.
- Residential, commercial, industrial and no-build zones can be drawn by
  hand, as a dragged rectangle (the initial setting) or by clicking points.
- Clicking a zone selects it and opens its window, with its type and a
  Remove button. Points can be dragged, added by double-clicking an edge and
  deleted by right-clicking them, with snapping to junctions and roads (35
  m) on or off. A zone drawn by hand has at most 64 points; zones smaller
  than 10 x 10 m and zones whose edges cross are refused.
- Buildings of the wrong use are removed while under construction, and
  buildings that start to go up in a no-build zone are cancelled, while
  time is running.
- A no-build zone can also remove the lots in it, finished buildings on them
  included (off by default): the streets along it are rebuilt without lots,
  every 10 seconds, waiting for streets with vehicles on them. The window
  shows how many streets wait. Tram tracks are left alone.
- Zones of Town Zoning and Smart Zoning can be added once, from a dialog
  shown the first time Easy Zoning runs in such a game. Smart Zoning's
  strips and Historic Preservation zones cannot be moved and are counted.
  The other mod's zones are left untouched.
- A read-only command for the remote probe (`state`) shows the zones, the
  last action and its timings (see `docs/e2e.md`).
