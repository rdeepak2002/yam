-- Only interactive Neovim sessions launched through this pane's PATH load this file.
-- Store data, never a script that could rerun commands on the work machine.
local api, fn, uv = vim.api, vim.fn, vim.uv or vim.loop
local path = vim.env.YAM_DIR .. '/nvim.json'
local restoring = vim.env.YAM_NVIM_RESUME == '1'
local flags = vim.json.decode(vim.env.YAM_NVIM_OPTIONS or '[]')
vim.env.YAM_NVIM_RESUME = nil
vim.env.YAM_NVIM_OPTIONS = nil
local pending, leaving = false, false

local function disk(name)
  local stat = uv.fs_stat(name)
  if not stat then return '' end
  return table.concat({ stat.size, stat.mtime.sec, stat.mtime.nsec, stat.ino }, ':')
end

local function save()
  local state = { cwd = fn.getcwd(-1, -1), tabs = {}, buffers = {}, active = fn.tabpagenr(), pid = fn.getpid() }
  state.options = flags
  local function buffer(buf)
    local id = tostring(buf)
    if state.buffers[id] then return id end
    local name = api.nvim_buf_get_name(buf)
    local options = vim.bo[buf]
    if options.buftype ~= '' then
      if fn.isdirectory(name) == 0 then name = '' end
      state.buffers[id] = { name = name }
      return id
    end
    local record = { name = name, swap = fn.swapname(buf) }
    local swap = uv.fs_stat(record.swap)
    if swap then record.inode = swap.ino end
    if options.modified then
      record.disk = disk(name)
      record.lines = api.nvim_buf_get_lines(buf, 0, -1, false)
      record.eol = options.endofline
      record.filetype = options.filetype
    end
    state.buffers[id] = record
    return id
  end
  local function layout(node)
    if node[1] ~= 'leaf' then
      return { kind = node[1], children = vim.tbl_map(layout, node[2]) }
    end
    local win = node[2]
    return { buffer = buffer(api.nvim_win_get_buf(win)),
             view = api.nvim_win_call(win, fn.winsaveview),
             active = api.nvim_tabpage_get_win(api.nvim_win_get_tabpage(win)) == win,
             width = api.nvim_win_get_width(win), height = api.nvim_win_get_height(win) }
  end
  for _, tab in ipairs(api.nvim_list_tabpages()) do
    table.insert(state.tabs, layout(fn.winlayout(api.nvim_tabpage_get_number(tab))))
  end
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if vim.bo[buf].buflisted and vim.bo[buf].buftype == '' then buffer(buf) end
  end
  local tmp = path .. '.' .. state.pid
  if fn.writefile({ vim.json.encode(state) }, tmp, 's') == 0 then
    assert(uv.fs_rename(tmp, path))
  end
end

local function restore()
  local state = vim.json.decode(table.concat(fn.readfile(path), '\n'))
  local buffers, views, swaps = {}, {}, {}
  if fn.isdirectory(state.cwd) == 1 then api.nvim_set_current_dir(state.cwd) end
  local function fullpath(swap) return uv.fs_realpath(fn.fnamemodify(swap, ':p')) or swap end
  for _, item in pairs(state.buffers) do
    if item.swap and item.inode then swaps[fullpath(item.swap)] = item.inode end
  end
  local hook = api.nvim_create_autocmd('SwapExists', { callback = function()
    local swap = vim.v.swapname
    local info, stat = fn.swapinfo(swap), uv.fs_stat(swap)
    -- Only rotate a dead editor's checkpointed swap. Keep a recovery copy in
    -- this pane so a second crash doesn't collide with an older .swp file.
    if stat and swaps[fullpath(swap)] == stat.ino and info.pid == 0 and not uv.kill(state.pid, 0) then
      local backup = path .. '.' .. state.pid .. '.' .. stat.ino .. '.swp'
      vim.v.swapchoice = uv.fs_link(swap, backup) and 'd' or 'e'
    end
  end })
  local function load(id)
    local item = state.buffers[id]
    local conflict = item.lines and disk(item.name) ~= item.disk
    local buf
    if conflict or item.name == '' then
      buf = api.nvim_create_buf(true, false)
      if conflict then
        api.nvim_echo({{'YAM · Disk changed. Edits recovered in an unnamed buffer.', 'WarningMsg'}}, true, {})
        vim.b[buf].yam_original_path = item.name
      end
    else
      -- :edit runs SwapExists. bufload and set_buf skip that decision hook.
      vim.cmd('keepalt edit ' .. fn.fnameescape(fn.fnamemodify(item.name, ':.')))
      buf = api.nvim_get_current_buf()
      vim.bo[buf].buflisted = true
    end
    if item.lines then
      api.nvim_buf_set_lines(buf, 0, -1, false, item.lines)
      vim.bo[buf].endofline = item.eol
      vim.bo[buf].filetype = item.filetype
      vim.bo[buf].modified = true
    end
    buffers[id] = buf
  end
  local function build(win, node)
    api.nvim_set_current_win(win)
    if node.buffer then
      api.nvim_win_set_buf(win, buffers[node.buffer])
      views[win] = node
      return
    end
    local wins = {win}
    for i = 2, #node.children do
      vim.cmd(node.kind == 'row' and 'rightbelow vsplit' or 'rightbelow split')
      wins[i] = api.nvim_get_current_win()
    end
    for i, child in ipairs(node.children) do build(wins[i], child) end
  end
  local initial = api.nvim_get_current_buf()
  local equalize = vim.o.equalalways
  local hidden = vim.o.hidden
  vim.o.hidden = true
  vim.o.equalalways = false
  local ok, err = pcall(function()
    for id in pairs(state.buffers) do load(id) end
    for i, tab in ipairs(state.tabs) do
      if i > 1 then vim.cmd('tabnew') end
      build(api.nvim_get_current_win(), tab)
    end
    vim.o.equalalways = equalize
    for win, item in pairs(views) do
      pcall(api.nvim_win_set_width, win, item.width)
      pcall(api.nvim_win_set_height, win, item.height)
      if item.active then api.nvim_set_current_win(win) end
    end
    api.nvim_set_current_tabpage(api.nvim_list_tabpages()[state.active])
    for win, item in pairs(views) do
      api.nvim_win_call(win, function() fn.winrestview(item.view) end)
    end
    if api.nvim_buf_is_valid(initial) and fn.bufwinid(initial) == -1 and
       api.nvim_buf_get_name(initial) == vim.env.YAM_DIR .. '/.recovering' and not vim.bo[initial].modified then
      pcall(api.nvim_buf_delete, initial, {})
    end
  end)
  if vim.o.equalalways ~= equalize then vim.o.equalalways = equalize end
  vim.o.hidden = hidden
  api.nvim_del_autocmd(hook)
  if not ok then error(err) end
end

local function schedule()
  if pending or leaving then return end
  pending = true
  vim.defer_fn(function()
    pending = false
    if leaving then return end
    local ok, err = pcall(save)
    if not ok then vim.notify('YAM checkpoint failed: ' .. tostring(err), vim.log.levels.WARN) end
  end, 350)
end

api.nvim_create_autocmd('VimEnter', { once = true, callback = vim.schedule_wrap(function()
  if restoring then
    local ok, err = pcall(restore)
    if not ok then
      vim.notify('YAM kept the recovery file at ' .. path .. ': ' .. tostring(err), vim.log.levels.ERROR)
      return
    end
  end
  api.nvim_create_autocmd({ 'BufEnter', 'BufWritePost', 'CursorMoved', 'CursorMovedI', 'TextChanged',
                            'TextChangedI', 'WinEnter', 'WinClosed', 'VimResized', 'DirChanged',
                            'WinResized', 'WinScrolled', 'TabEnter', 'TabClosed' }, { callback = schedule })
  api.nvim_create_autocmd('VimLeavePre', { callback = function()
    leaving = true
    if vim.v.dying == 0 then fn.delete(path) end
  end })
  schedule()
end) })
