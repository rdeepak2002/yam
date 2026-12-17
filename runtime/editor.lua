-- One in-memory Neovim document per editor. The GUI owns disk and SSH I/O.
-- No project path, init.lua, modelines, swap files, plugins or ShaDa.
local api = vim.api
local buffer = api.nvim_get_current_buf()
vim.opt.modeline = false
vim.opt.swapfile = false
vim.opt.undofile = false
vim.opt.hidden = false
vim.opt.wrap = false
vim.opt.expandtab = true
vim.opt.shiftwidth = 4
vim.opt.tabstop = 4
vim.opt.ignorecase = true
vim.opt.smartcase = true
vim.opt.shortmess:append('I')
vim.opt.more = false
vim.bo.buftype = 'acwrite'
vim.bo.fixendofline = false
local action, trailing, version, newline = nil, false, -1, '\n'
local lastHeight, lastWidth
local ticket, answered = 0, -1
local function write(data)
    if answered == ticket then return end
    answered = ticket
    data.ticket = ticket
    io.stdout:write(vim.json.encode(data) .. '\n')
    io.stdout:flush()
end

local function host(name)
    return function() action = name end
end

vim.keymap.set('n', 'ZZ', host('writeQuit'))
vim.keymap.set('n', 'ZQ', host('quit'))
api.nvim_create_autocmd('BufWriteCmd', {buffer = buffer, callback = host('save')})

-- Intercept commands that refer to the workspace. Never let an SSH buffer
-- turn a write, shell escape or file-open command into a local operation.
local commands = {
    w = 'save', write = 'save', ['w!'] = 'save', q = 'quit', quit = 'quit',
    ['q!'] = 'quit', wq = 'writeQuit', ['wq!'] = 'writeQuit', x = 'writeQuit',
    exit = 'writeQuit', NERDTreeToggle = 'files', NERDTreeFocus = 'focusFiles',
    e = 'reload', ['e!'] = 'reload', edit = 'reload', vs = 'right', vsplit = 'right',
    sp = 'down', split = 'down', bn = 'next', bp = 'previous',
}
local function submit()
    local cmd = vim.trim(vim.fn.getcmdline())
    if vim.fn.getcmdtype() ~= ':' then return '<CR>' end
    action = commands[cmd]
    if action then return '<C-c>' end
    if cmd:match('^%d+$') or cmd == '$' or cmd == 'noh' or cmd == 'nohlsearch'
        or cmd == 'undo' or cmd == 'redo' or cmd == 'sort' or cmd == '%sort'
        or (cmd:match("^[%%'<>,%d]*s/") and not cmd:find('[|\\]')) then
        return '<CR>'
    end
    action = 'unsupported'
    return '<C-c>'
end
for _, key in ipairs({'<CR>', '<C-j>'}) do
    vim.keymap.set('c', key, submit, {expr = true})
end
-- Keep an in-memory buffer from evaluating expressions on the local host.
for _, mode in ipairs({'i', 'c'}) do
    vim.keymap.set(mode, '<C-r>=', '<Nop>')
end

-- Positions crossing the bridge are UTF-8 byte offsets, including CRLF.
local function offset(row, column)
    return api.nvim_buf_get_offset(buffer, row - 1) + column + (row - 1) * (#newline - 1)
end

local function reply()
    if api.nvim_get_current_buf() ~= buffer then error('The editor buffer changed.') end
    local current = api.nvim_win_get_cursor(0)
    local mode = api.nvim_get_mode().mode
    local data = {mode = mode, cursor = offset(current[1], current[2]), action = action}
    if mode == 'v' or mode == 'V' or mode == '\22' then
        local anchor = vim.fn.getpos('v')
        data.anchor = offset(anchor[2], anchor[3] - 1)
    elseif mode == 'c' then
        data.prompt = vim.fn.getcmdtype() .. vim.fn.getcmdline()
    end
    local changed = api.nvim_buf_get_changedtick(buffer)
    if changed ~= version then
        local lines = api.nvim_buf_get_lines(buffer, 0, -1, true)
        data.text = table.concat(lines, newline) .. (trailing and newline or '')
        version = changed
    end
    if vim.v.errmsg ~= '' then
        data.error = vim.v.errmsg
        vim.v.errmsg = ''
    end
    data.top = offset(vim.fn.line('w0'), 0)
    action = nil
    write(data)
end

local function run(request)
    if request.text then
        local content = request.text
        -- For mixed endings preserve the CR on the lines that have one.
        -- Removing two bytes from a bare final LF would drop a character.
        newline = content:find('\r\n', 1, true) and not content:find('[^\r]\n')
            and content:sub(1, 1) ~= '\n' and '\r\n' or '\n'
        trailing = content:sub(-1) == '\n'
        if trailing then content = content:sub(1, -#newline - 1) end
        local undo = vim.bo.undolevels
        vim.bo.undolevels = -1
        api.nvim_buf_set_lines(buffer, 0, -1, true, vim.split(content, newline, {plain = true}))
        vim.bo.undolevels = undo
        version = api.nvim_buf_get_changedtick(buffer)
    end
    if request.row then api.nvim_win_set_cursor(0, {request.row, request.column}) end
    if request.rows ~= lastHeight or request.columns ~= lastWidth then
        lastHeight, lastWidth = request.rows, request.columns
        vim.o.lines = math.max(4, lastHeight + 1)
        vim.o.columns = math.max(20, lastWidth)
        vim.o.scroll = math.max(1, math.floor(lastHeight / 2))
    end
    for _, mapping in ipairs(request.mappings or {}) do
        local rhs = mapping.rhs or host(mapping.action)
        vim.keymap.set(mapping.mode, mapping.lhs, rhs)
    end
end

-- Vim can synchronously wait for a second character (diw, f{char}, g…).
-- The event loop can still service a fast input call during that wait.
local uv = vim.uv or vim.loop
local stdin = uv.new_pipe(false)
stdin:open(0)
local pending = false
local function sendkey(key)
    api.nvim_input(key)
    if pending then return end
    pending = true
    vim.defer_fn(function()
        pending = false
        local ok, reason = pcall(reply)
        if not ok then write({failure = tostring(reason)}) end
    end, 3)
end

local partial = ''
stdin:read_start(function(_, data)
    if not data then
        stdin:read_stop()
        api.nvim_input('<Esc><C-c>')
        vim.schedule(function() vim.cmd('qa!') end)
        return
    end
    partial = partial .. data
    local stop = partial:find('\n', 1, true)
    if not stop then return end
    local request = vim.json.decode(partial:sub(1, stop-1))
    partial = partial:sub(stop+1)
    if pending then
        sendkey(request.key)
    else
        vim.schedule(function()
            local ok, reason = pcall(run, request)
            if ok then sendkey(request.key) else write({failure = tostring(reason)}) end
        end)
    end
    ticket = ticket + 1
    local current = ticket
    local wake = uv.new_timer()
    wake:start(35, 0, function()
        wake:close()
        if pending and current == ticket and api.nvim_get_mode().blocking then
            write({waiting = true})
        end
    end)
end)
