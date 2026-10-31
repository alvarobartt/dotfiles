local M = {}

local ns = vim.api.nvim_create_namespace("splash")
local MAX_SCALE = 2
local POKEGET_TIMEOUT_MS = 500
local MAGICK_TIMEOUT_MS = 1500
local CACHE_DIR = vim.fn.stdpath("cache") .. "/splash/sprites"
local CACHE_MAX = 1025
local PREFETCH = 5
local POKEDEX_SIZE = 1025
local SPRITE_URL = "https://raw.githubusercontent.com/PokeAPI/sprites/master/sprites/pokemon/%d.png"

local function crop(grid)
  local top, bottom, left, right
  for y, row in ipairs(grid) do
    for x, px in ipairs(row) do
      if px then
        top, bottom = top or y, y
        left, right = math.min(left or x, x), math.max(right or x, x)
      end
    end
  end
  if not top then
    return nil
  end
  local out = {}
  for y = top, bottom do
    local row = {}
    for x = left, right do
      row[#row + 1] = grid[y][x] or false
    end
    out[#out + 1] = row
  end
  return out
end

local function bundled()
  local sprite = require("splash.sprite")
  local grid = {}
  for _, line in ipairs(sprite.rows) do
    local row = {}
    for i = 1, #line do
      row[i] = sprite.palette[line:sub(i, i)] or false
    end
    grid[#grid + 1] = row
  end
  return grid
end

local function decode_ansi(text)
  local grid = {}
  for line in (text .. "\n"):gmatch("(.-)\r?\n") do
    local upper, lower = {}, {}
    local fg, bg = false, false
    local i = 1
    while i <= #line do
      local params, after = line:match("^\27%[([%d;]*)m()", i)
      if params then
        local p = vim.split(params, ";", { plain = true })
        local j = 1
        while j <= #p do
          local code = tonumber(p[j]) or 0
          if (code == 38 or code == 48) and p[j + 1] == "2" then
            local hex = ("#%02x%02x%02x"):format(tonumber(p[j + 2]) or 0, tonumber(p[j + 3]) or 0, tonumber(p[j + 4]) or 0)
            if code == 38 then fg = hex else bg = hex end
            j = j + 5
          else
            if code == 0 then fg, bg = false, false
            elseif code == 39 then fg = false
            elseif code == 49 then bg = false
            end
            j = j + 1
          end
        end
        i = after
      else
        local ch = line:match("^[%z\1-\127\194-\244][\128-\191]*", i)
        if ch == "▀" then
          upper[#upper + 1], lower[#lower + 1] = fg, bg
        elseif ch == "▄" then
          upper[#upper + 1], lower[#lower + 1] = bg, fg
        elseif ch == "█" then
          upper[#upper + 1], lower[#lower + 1] = fg, fg
        else
          upper[#upper + 1], lower[#lower + 1] = bg, bg
        end
        i = i + #ch
      end
    end
    grid[#grid + 1] = upper
    grid[#grid + 1] = lower
  end
  return crop(grid)
end

local function pokeget()
  if vim.fn.executable("pokeget") ~= 1 then
    return nil
  end
  local ok, res = pcall(function()
    return vim.system({ "pokeget", "random", "--hide-name" }, { text = true }):wait(POKEGET_TIMEOUT_MS)
  end)
  if not ok or res.code ~= 0 or not res.stdout or res.stdout == "" then
    return nil
  end
  local decoded_ok, grid = pcall(decode_ansi, res.stdout)
  return decoded_ok and grid or nil
end

local function cached()
  return vim.fn.glob(CACHE_DIR .. "/*.png", true, true)
end

local function from_image(path, max_w, max_h)
  local ok, res = pcall(function()
    return vim.system({
      "magick", path, "-trim", "+repage",
      "-sample", ("%dx%d>"):format(max_w, max_h),
      "-depth", "8", "-alpha", "on", "PAM:-",
    }, { text = false }):wait(MAGICK_TIMEOUT_MS)
  end)
  if not ok or res.code ~= 0 or not res.stdout then
    return nil
  end
  local out = res.stdout
  local header_end = out:find("ENDHDR\n", 1, true)
  if not header_end then
    return nil
  end
  local header = out:sub(1, header_end)
  local w, h = tonumber(header:match("WIDTH (%d+)")), tonumber(header:match("HEIGHT (%d+)"))
  local depth = tonumber(header:match("DEPTH (%d+)"))
  if not (w and h and depth and depth >= 3) or #out < header_end + 6 + w * h * depth then
    return nil
  end
  local grid, pos = {}, header_end + 7
  for y = 1, h do
    local row = {}
    for x = 1, w do
      local r, g, b, a = out:byte(pos, pos + 3)
      if depth < 4 then
        a = 255
      end
      row[x] = a >= 128 and ("#%02x%02x%02x"):format(r, g, b) or false
      pos = pos + depth
    end
    grid[y] = row
  end
  return crop(grid)
end

local function prefetch()
  if vim.fn.executable("curl") ~= 1 then
    return
  end
  vim.fn.mkdir(CACHE_DIR, "p")
  local have = {}
  for _, path in ipairs(cached()) do
    have[vim.fn.fnamemodify(path, ":t:r")] = true
  end
  for _, part in ipairs(vim.fn.glob(CACHE_DIR .. "/*.part", true, true)) do
    local stat = vim.uv.fs_stat(part)
    if stat and os.time() - stat.mtime.sec > 60 then
      vim.uv.fs_unlink(part)
    end
  end
  local missing = CACHE_MAX - vim.tbl_count(have)
  for _ = 1, math.min(PREFETCH, missing) do
    local id = tostring(math.random(POKEDEX_SIZE))
    if not have[id] then
      have[id] = true
      local dest = ("%s/%s.png"):format(CACHE_DIR, id)
      pcall(vim.system, {
        "sh", "-c", 'curl -sfL --max-time 20 -o "$1.part" "$2" && mv "$1.part" "$1" || rm -f "$1.part"',
        "sh", dest, SPRITE_URL:format(id),
      }, { detach = true })
    end
  end
end

local function pick_source()
  if vim.fn.executable("magick") == 1 then
    local images = cached()
    if #images > 0 then
      local path = images[math.random(#images)]
      local last, last_size
      local function sprite(width, height)
        local size = width .. "x" .. height
        if size ~= last_size then
          last = from_image(path, width, (height - 3) * 2)
          last_size = size
        end
        return last, 1
      end
      if sprite(vim.o.columns, vim.o.lines) then
        return sprite
      end
    end
  end
  local grid = pokeget() or bundled()
  return function()
    return grid, MAX_SCALE
  end
end

local groups = {}
local function group(fg, bg)
  local name = ("Splash_%s_%s"):format(fg and fg:sub(2) or "none", bg and bg:sub(2) or "none")
  if not groups[name] then
    vim.api.nvim_set_hl(0, name, { fg = fg or nil, bg = bg or nil })
    groups[name] = true
  end
  return name
end

local function render(source, buf, win)
  if not (vim.api.nvim_buf_is_valid(buf) and vim.api.nvim_win_is_valid(win)) then
    return
  end
  local width, height = vim.api.nvim_win_get_width(win), vim.api.nvim_win_get_height(win)
  local grid, max_scale = source(width, height)
  if not grid then
    grid, max_scale = bundled(), MAX_SCALE
  end
  local w, h = #grid[1], #grid
  local caption = ("NVIM v%s"):format(tostring(vim.version()))
  local function pixel(x, y, s)
    local row = grid[math.floor(y / s) + 1]
    return row and row[math.floor(x / s) + 1] or false
  end

  local s = max_scale
  while s > 1 and (w * s > width or math.ceil(h * s / 2) + 2 > height) do
    s = s - 1
  end
  local cols, rows = w * s, math.ceil(h * s / 2)
  local left = math.max(0, math.floor((width - cols) / 2))
  local top = math.max(0, math.floor((height - rows - 2) / 2))

  local lines, marks = {}, {}
  for _ = 1, top do
    lines[#lines + 1] = ""
  end
  for r = 0, rows - 1 do
    local chunks, bytes = { string.rep(" ", left) }, left
    for c = 0, cols - 1 do
      local t, b = pixel(c, 2 * r, s), pixel(c, 2 * r + 1, s)
      local ch, hl = " ", nil
      if t then
        ch, hl = "▀", group(t, b)
      elseif b then
        ch, hl = "▄", group(b, false)
      end
      chunks[#chunks + 1] = ch
      if hl then
        marks[#marks + 1] = { #lines, bytes, bytes + #ch, hl }
      end
      bytes = bytes + #ch
    end
    lines[#lines + 1] = (table.concat(chunks):gsub("%s+$", ""))
  end
  lines[#lines + 1] = ""
  local pad = math.max(0, math.floor((width - #caption) / 2))
  lines[#lines + 1] = string.rep(" ", pad) .. caption
  marks[#marks + 1] = { #lines - 1, pad, pad + #caption, "LineNr" }

  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].modified = false
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for _, m in ipairs(marks) do
    vim.api.nvim_buf_set_extmark(buf, ns, m[1], m[2], { end_col = m[3], hl_group = m[4] })
  end
end

local function open()
  local buf, win = vim.api.nvim_get_current_buf(), vim.api.nvim_get_current_win()
  if vim.api.nvim_buf_get_name(buf) ~= "" or vim.bo[buf].modified or vim.api.nvim_buf_line_count(buf) > 1 then
    return
  end
  math.randomseed(vim.uv.hrtime())
  local source = pick_source()
  prefetch()

  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.bo[buf].buflisted = false
  vim.bo[buf].filetype = "splash"
  for opt, value in pairs({
    number = false,
    relativenumber = false,
    cursorline = false,
    list = false,
    signcolumn = "no",
    colorcolumn = "",
    statuscolumn = "",
    wrap = false,
  }) do
    vim.api.nvim_set_option_value(opt, value, { scope = "local", win = win })
  end
  for _, key in ipairs({ "i", "a", "o" }) do
    vim.keymap.set("n", key, "<cmd>enew<cr>" .. key, { buffer = buf, nowait = true, silent = true })
  end
  vim.keymap.set("n", "q", "<cmd>quit<cr>", { buffer = buf, nowait = true, silent = true })

  render(source, buf, win)
  local augroup = vim.api.nvim_create_augroup("splash", { clear = true })
  vim.api.nvim_create_autocmd({ "VimResized", "WinResized", "ColorScheme" }, {
    group = augroup,
    callback = function(ev)
      if not vim.api.nvim_buf_is_valid(buf) then
        vim.api.nvim_del_augroup_by_id(augroup)
        return
      end
      if ev.event == "ColorScheme" then
        groups = {}
      end
      local w = vim.fn.bufwinid(buf)
      if w ~= -1 then
        render(source, buf, w)
      end
    end,
  })
end

function M.setup()
  vim.opt.shortmess:append("I")
  local from_stdin = false
  vim.api.nvim_create_autocmd("StdinReadPre", {
    once = true,
    callback = function()
      from_stdin = true
    end,
  })
  vim.api.nvim_create_autocmd("VimEnter", {
    once = true,
    callback = function()
      if vim.fn.argc() == 0 and not from_stdin then
        open()
      end
    end,
  })
end

return M
