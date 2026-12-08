rex.bind("ctrl+alt+k", "client.scroll.lines", { count = -1 })
rex.bind("ctrl+alt+j", "client.scroll.lines", { count = 1 })
rex.bind("ctrl+alt+u", "client.scroll.page_up")
rex.bind("ctrl+alt+d", "client.scroll.page_down")
rex.bind("ctrl+alt+g", "client.scroll.top")
rex.bind("ctrl+alt+shift+g", "client.scroll.bottom")

-- A doubled prefix still sends Ctrl+S to the terminal.
rex.bind("ctrl+s>ctrl+s", "pane.send_key", { key = "ctrl+s" })
rex.bind("ctrl+s>x", "pane.close")
rex.bind("ctrl+s>alt+k", "pane.focus_next")
rex.bind("ctrl+s>alt+j", "pane.focus_previous")
rex.bind("ctrl+s>-", "pane.split", { direction = "down" })
rex.bind("ctrl+s>\\", "pane.split", { direction = "right" })
rex.bind("ctrl+s>shift+h", "pane.move", { direction = "left" })
rex.bind("ctrl+s>shift+l", "pane.move", { direction = "right" })
rex.bind("ctrl+s>shift+k", "pane.move", { direction = "up" })
rex.bind("ctrl+s>shift+j", "pane.move", { direction = "down" })
rex.bind("ctrl+s>h", "pane.focus", { direction = "left" })
rex.bind("ctrl+s>l", "pane.focus", { direction = "right" })
rex.bind("ctrl+s>k", "pane.focus", { direction = "up" })
rex.bind("ctrl+s>j", "pane.focus", { direction = "down" })

rex.bind("ctrl+s>g", "session.switch")

rex.bind("ctrl+s>n", "client.tab.next")
rex.bind("ctrl+s>p", "client.tab.previous")
rex.bind("ctrl+s>shift+7", "client.tab.close")
rex.bind("ctrl+s>shift+.", "client.tab.move", { direction = "forward" })
rex.bind("ctrl+s>shift+,", "client.tab.move", { direction = "backward" })
rex.bind("ctrl+s>,", "client.tab.rename")
rex.bind("ctrl+s>1", "client.tab.goto", { index = 1 })
rex.bind("ctrl+s>2", "client.tab.goto", { index = 2 })
rex.bind("ctrl+s>3", "client.tab.goto", { index = 3 })
rex.bind("ctrl+s>4", "client.tab.goto", { index = 4 })
rex.bind("ctrl+s>5", "client.tab.goto", { index = 5 })
rex.bind("ctrl+s>6", "client.tab.goto", { index = 6 })
rex.bind("ctrl+s>7", "client.tab.goto", { index = 7 })
rex.bind("ctrl+s>8", "client.tab.goto", { index = 8 })
rex.bind("ctrl+s>9", "client.tab.goto", { index = 9 })

rex.bind("ctrl+s>shift+=", "client.font.increase")
rex.bind("ctrl+s>shift+-", "client.font.decrease")
rex.bind("ctrl+s>backspace", "client.font.reset")
rex.bind("ctrl+s>shift+r", "client.config.reload")

local function pane_rect(node, block_id)
  if not node then return end
  if node.block_id == block_id then return node.rect end
  if node.split then
    return pane_rect(node.split.before, block_id) or pane_rect(node.split.after, block_id)
  end
end

local function scrollback_placement(block_id)
  local session, err = rex.session.view {}
  if not session then error(err, 0) end

  for _, window in ipairs(session.windows or {}) do
    for _, layer in ipairs(window.layers or {}) do
      local rect = pane_rect(layer.layout, block_id)
      if rect then
        -- The layout retains the unzoomed rectangle even when the pane fills the tab.
        if window.zoomed_block_id == block_id or window.tiled_zoomed_block_id == block_id then
          rect = { 0, 0, 1, 1 }
        end
        return window.window_id, rect
      end
    end
  end
  error("The source pane is no longer in a tab", 0)
end

rex.action {
  name = "nvim_scrollback",
  title = "Browse Scrollback in Neovim",
  args = { focus = "boolean?" },
  run = function(ctx, args)
    assert(ctx.block_id, "Focus a terminal pane first")
    assert(not ctx.server, "The Neovim scrollback viewer is only installed locally")
    local terminal = "com.superlogical.terminal"
    local directory, err = rex.block.call(terminal, "pwd")
    if not directory then error(err, 0) end

    local window_id, bounds = scrollback_placement(ctx.block_id)
    local view, open_err = rex.session.new_layer {
      window_id = window_id,
      bounds = bounds,
      focus = args.focus ~= false,
      layout = rex.layout.block {
        flavor = terminal .. ".shell",
        label = "Rex Scrollback",
        options = {
          command = {
            nvim, "-n", "-i", "NONE", "-u", nvim_init,
            "--cmd", string.format("lua dofile(%q)", launcher),
          },
          cwd = directory.cwd,
          env = { KSB_REX_SOURCE = ctx.block_id, KSB_REX_PATH = rex_cli },
        },
      },
    }
    if not view then error(open_err, 0) end
    return view
  end,
}
rex.bind("ctrl+s>]", "nvim_scrollback")
