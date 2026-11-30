-- Rex's pane keys on the home row: alt+cmd+arrows stay bound, these are the
-- same client actions by name, so they show in the palette. The binding fires
-- before the pty, which is what moves panes from inside Neovim too. No wrap and
-- no other windows: focus stops at the layout edge.

rex.bind("alt+cmd+h", "pane.focus.left")
rex.bind("alt+cmd+j", "pane.focus.down")
rex.bind("alt+cmd+k", "pane.focus.up")
rex.bind("alt+cmd+l", "pane.focus.right")
