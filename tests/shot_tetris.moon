-- tests/shot_tetris.moon — reproducible README screenshot for pyro-tetris.
--
--   mkdir -p /tmp/tet-e2e/project && cd /tmp/tet-e2e   (project = any git dir with a file)
--   install the plugin into <pyro exe dir>/plugins/installed/tetris
--   cd /tmp/tet-e2e && pyro --shot /path/to/tests/shot_tetris.moon     (needs the `shot` build)
-- Hard-drops a handful of pieces so the board shows stacked tetrominoes,
-- then saves docs/screenshot.png-style output to /tmp/tet-e2e/shot-tetris.png.

shot.init({ width: 1000, height: 900, scale: 1, project: "/tmp/tet-e2e/project", file: "/tmp/tet-e2e/project/notes.txt" })
shot.wait_ms(4000)

shot.command("tetris:play")
shot.wait_ms(600)

-- {horizontal moves (negative = left), rotations, hard drop} per piece
plan = {
  { -4, 0 }, { -3, 1 }, { -1, 0 }, { 0, 1 }, { 2, 0 }, { 3, 1 }
  { -4, 1 }, { -2, 0 }, { 1, 1 }, { 4, 0 }, { -3, 0 }, { 2, 1 }
}

for step in *plan
  dx, rot = step[1], step[2]
  for i = 1, rot
    shot.tui_key("Up")
  if dx < 0
    for i = 1, -dx
      shot.tui_key("Left")
  else
    for i = 1, dx
      shot.tui_key("Right")
  shot.tui_key("Space")
  shot.wait_ms(80)

shot.wait_ms(300)
shot.capture_png("/tmp/tet-e2e/shot-tetris.png")
print "SHOT_DONE"
