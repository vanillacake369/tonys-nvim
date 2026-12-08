local H = require("tests.helpers")
local lsp = require("plugins.core.lsp")
local keymaps = require("config.keymaps")

-- GIVEN: 한글이 포함된 줄에서 UTF-16 offset 편집을 돌려주는 서버.
local original_buf = vim.api.nvim_get_current_buf()
local bufnr = vim.api.nvim_create_buf(false, true)
vim.api.nvim_buf_set_name(bufnr, H.temp_root() .. "/refactor.txt")
vim.api.nvim_set_current_buf(bufnr)
local source = { '가 := compute("x") + 1', "second line" }
vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, source)
local uri = vim.uri_from_bufnr(bufnr)

local function lines()
    return vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
end

local function edit(new_text)
    -- "가" 는 UTF-8 3바이트, UTF-16 1 code unit 이다. 0..1 이 첫 글자만 가리켜야 한다.
    return {
        changes = {
            [uri] = {
                {
                    range = { start = { line = 0, character = 0 }, ["end"] = { line = 0, character = 1 } },
                    newText = new_text,
                },
            },
        },
    }
end

local server_actions = {
    { title = "Extract variable", kind = "refactor.extract.variable", edit = edit("추출") },
    { title = "Introduce parameter", kind = "refactor.introduce.parameter", edit = edit("도입") },
    { title = "Inline variable", kind = "refactor.inline", edit = edit("인라인") },
    { title = "Fix typo", kind = "quickfix", edit = edit("fix") },
    { title = "Generate Getters and Setters", kind = "source.generate.accessors", edit = edit("get") },
    { title = "Organize imports", kind = "source.organizeImports", edit = edit("imports") },
    { title = "Override/Implement Methods...", kind = "source.overrideMethods", edit = edit("override") },
    { title = "Untyped command", command = "noop" },
}

local capabilities = {
    codeActionProvider = true,
    callHierarchyProvider = true,
    typeHierarchyProvider = true,
    positionEncoding = "utf-16",
}
local supported = true
local client_id, log = H.fake_lsp("fake_refactor", capabilities, {
    ["textDocument/codeAction"] = function()
        -- 실서버처럼 only 를 무시하고 전체 목록을 반환한다. 필터는 클라이언트 계약이다.
        return supported and vim.deepcopy(server_actions) or {}
    end,
    ["textDocument/prepareCallHierarchy"] = function()
        return { { name = "compute", kind = 12, uri = uri, range = {}, selectionRange = {} } }
    end,
    ["callHierarchy/outgoingCalls"] = function()
        -- fromRanges 는 호출한 쪽의 위치다. 이동 대상은 to 의 selectionRange 다.
        return {
            {
                to = {
                    name = "Println",
                    kind = 12,
                    uri = uri,
                    range = { start = { line = 1, character = 0 }, ["end"] = { line = 1, character = 6 } },
                    selectionRange = { start = { line = 1, character = 7 }, ["end"] = { line = 1, character = 11 } },
                },
                fromRanges = { { start = { line = 0, character = 5 }, ["end"] = { line = 0, character = 12 } } },
            },
        }
    end,
    ["callHierarchy/incomingCalls"] = function()
        return {
            {
                from = {
                    name = "caller",
                    kind = 12,
                    uri = uri,
                    range = { start = { line = 1, character = 0 }, ["end"] = { line = 1, character = 6 } },
                    selectionRange = { start = { line = 1, character = 0 }, ["end"] = { line = 1, character = 6 } },
                },
                fromRanges = { { start = { line = 1, character = 7 }, ["end"] = { line = 1, character = 11 } } },
            },
        }
    end,
})

local function last_request(method)
    for index = #log, 1, -1 do
        if log[index].method == method then
            return log[index].params
        end
    end
end

local function titles(select)
    return vim.tbl_map(function(item)
        return item.action.title
    end, select.items)
end

local function reset()
    vim.cmd("normal! \27")
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, source)
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
end

local function run(action, choose)
    local ui = H.capture_ui(choose)
    local ok, err = pcall(action)
    vim.wait(200, function()
        return #ui.selects > 0 or #ui.notes > 0
    end)
    vim.wait(20)
    ui.restore()
    assert(ok, err)
    return ui
end

local function pick(title)
    return function(items)
        for _, item in ipairs(items) do
            if item.action.title == title then
                return item
            end
        end
    end
end

-- WHEN/THEN: Refactor 는 refactor 계열만 보여 주고 선택한 편집을 UTF-16 기준으로 적용한다.
reset()
local ui = run(lsp.refactor, pick("Extract variable"))
H.assert_eq(
    titles(ui.selects[1]),
    { "Extract variable", "Introduce parameter", "Inline variable" },
    "Refactor should list only the refactor hierarchy, including introduce and inline"
)
H.assert_eq(
    last_request("textDocument/codeAction").context.only,
    { "refactor" },
    "Refactor should request context.only"
)
H.assert_eq(lines()[1], '추출 := compute("x") + 1', "Refactor edit should replace exactly one UTF-16 code unit")

-- 취소하면 버퍼가 바뀌지 않는다.
reset()
ui = run(lsp.refactor, nil)
H.assert_eq(#ui.selects, 1, "Refactor should still offer the list before cancel")
H.assert_eq(lines(), source, "cancelled Refactor must not change the buffer")

-- 미지원 위치에서는 목록 없이 알리고 버퍼를 보존한다.
reset()
supported = false
ui = run(lsp.refactor, pick("Extract variable"))
supported = true
H.assert_eq(#ui.selects, 0, "unsupported position should not open a list")
H.assert_eq(#ui.notes, 1, "unsupported position should explain why nothing happened")
H.assert_eq(lines(), source, "unsupported position must not change the buffer")

-- Visual 문자 선택은 선택 범위를 그대로 보낸다.
reset()
vim.cmd("normal! wwve")
ui = run(lsp.refactor, nil)
local range = last_request("textDocument/codeAction").range
H.assert_eq(
    { range.start.line, range.start.character, range["end"].line, range["end"].character },
    { 0, 5, 0, 12 },
    "charwise Visual range should use UTF-16 columns of the selection"
)
H.assert_eq(vim.api.nvim_get_mode().mode, "n", "Refactor should not leave the user in Visual mode")

-- Visual 줄 선택은 줄 전체를 보낸다.
reset()
vim.cmd("normal! V")
ui = run(lsp.refactor, nil)
range = last_request("textDocument/codeAction").range
H.assert_eq({ range.start.line, range.start.character, range["end"].line }, { 0, 0, 0 }, "linewise Visual range")
H.assert_eq(range["end"].character >= 20, true, "linewise Visual range should reach the end of the line")

-- 블록 선택은 연속 범위가 아니므로 요청하지 않고 다시 선택하도록 안내한다.
reset()
local before = #log
vim.cmd("normal! \22j")
ui = run(lsp.refactor, pick("Extract variable"))
H.assert_eq(#log, before, "block selection must not send a code action request")
H.assert_eq(#ui.selects, 0, "block selection must not open a list")
H.assert_eq(ui.notes[1].message:find("v or V", 1, true) ~= nil, true, "block selection should say how to reselect")
H.assert_eq(lines(), source, "block selection must not change the buffer")

-- Generate 는 source.generate 계열만 보여 준다.
reset()
ui = run(lsp.generate, pick("Generate Getters and Setters"))
H.assert_eq(
    titles(ui.selects[1]),
    { "Generate Getters and Setters", "Override/Implement Methods..." },
    "Generate should list only the verified generation kinds"
)
H.assert_eq(
    last_request("textDocument/codeAction").context.only,
    { "source.generate", "source.overrideMethods" },
    "Generate should request the verified kinds"
)
H.assert_eq(lines()[1], 'get := compute("x") + 1', "Generate should apply the selected edit")

-- 여러 client 가 붙으면 양쪽 결과를 합치고 각 client 의 편집을 적용한다.
reset()
local second_id = H.fake_lsp("fake_second", { codeActionProvider = true }, {
    ["textDocument/codeAction"] = function()
        return { { title = "Extract constant", kind = "refactor.extract.constant", edit = edit("상수") } }
    end,
})
ui = run(lsp.refactor, pick("Extract constant"))
H.assert_eq(#ui.selects[1].items, 4, "Refactor should merge actions from every attached client")
H.assert_eq(lines()[1], '상수 := compute("x") + 1', "Refactor should apply the second client's edit")
H.stop_lsp(second_id)

-- Hierarchy 는 서버가 지원하는 관계만 제안하고 선택 결과에서 대상 줄로 이동할 수 있다.
reset()
local qf_before = vim.fn.getqflist({ id = 0 }).id
ui = run(function()
    lsp.hierarchy()
    vim.wait(200, function()
        return vim.fn.getqflist({ id = 0 }).id ~= qf_before
    end)
end, function(items)
    return items[1]
end)
H.assert_eq(
    vim.tbl_map(function(item)
        return item.label
    end, ui.selects[1].items),
    { "Incoming Calls", "Outgoing Calls", "Supertypes", "Subtypes" },
    "Hierarchy should offer every relation the server supports"
)
local qf = vim.fn.getqflist()
H.assert_eq(#qf, 1, "Incoming Calls should fill the quickfix list")
H.assert_eq({ qf[1].bufnr, qf[1].lnum, qf[1].col }, { bufnr, 2, 8 }, "quickfix entry should point at the call site")
vim.cmd("cclose")
vim.api.nvim_set_current_buf(bufnr)
vim.cmd("cfirst")
H.assert_eq(vim.api.nvim_win_get_cursor(0), { 2, 7 }, "selecting the relation should move to the call site")

-- Outgoing Calls 는 호출 지점이 아니라 호출되는 대상의 위치로 이동한다.
reset()
ui = run(function()
    lsp.hierarchy()
    vim.wait(200, function()
        local list = vim.fn.getqflist()
        return #list == 1 and list[1].text == "Println"
    end)
end, function(items)
    return items[2]
end)
qf = vim.fn.getqflist()
H.assert_eq({ qf[1].bufnr, qf[1].lnum, qf[1].col, qf[1].text }, { bufnr, 2, 8, "Println" }, "Outgoing Calls target")
vim.cmd("cclose")
vim.api.nvim_set_current_buf(bufnr)

-- 계층 기능이 없는 서버에서는 목록 없이 알린다.
H.stop_lsp(client_id)
local plain_id = H.fake_lsp("fake_plain", { hoverProvider = true }, {})
reset()
ui = run(lsp.hierarchy, function(items)
    return items[1]
end)
H.assert_eq(#ui.selects, 0, "Hierarchy without server support should not open a list")
H.assert_eq(#ui.notes, 1, "Hierarchy without server support should explain itself")
ui = run(lsp.refactor, nil)
H.assert_eq(#ui.selects, 0, "Refactor without a code action provider should not open a list")
H.assert_eq(#ui.notes, 1, "Refactor without a code action provider should explain itself")
H.stop_lsp(plain_id)

-- 새 진입점은 desc 를 가진 registry 항목으로 선언한다.
local function find_key(group, lhs, mode)
    for _, item in ipairs(keymaps.definitions[group]) do
        local modes = type(item.mode) == "table" and item.mode or { item.mode or "n" }
        if item[1] == lhs and vim.tbl_contains(modes, mode) then
            return item
        end
    end
end
H.assert_eq(find_key("code", "<leader>cr", "n").desc, "Refactor", "<leader>cr should be declared in Normal mode")
H.assert_eq(find_key("code", "<leader>cr", "x").desc, "Refactor", "<leader>cr should be declared in Visual mode")
H.assert_eq(find_key("code", "<leader>cg", "n").desc, "Generate Code", "<leader>cg should be declared")
H.assert_eq(find_key("lsp_actions", "grh", "n").desc, "Call/Type Hierarchy", "grh should be declared")
H.assert_eq(find_key("lsp_actions", "gra", "n").desc, "Code Actions", "gra should keep its contract")
-- <leader>c* 는 LSP 가 없어도 존재해야 Vim 의 c 연산자로 떨어지지 않는다.
for _, lhs in ipairs({ "<leader>cr", "<leader>cg", "<leader>co", "<leader>ci" }) do
    local mapping = vim.fn.maparg(lhs, "n", false, true)
    H.assert_eq({ mapping.buffer, mapping.desc ~= nil }, { 0, true }, lhs .. " should be mapped globally")
end
H.assert_eq(find_key("lsp_actions", "grt", "n").desc, "Type Definitions", "grt should keep its contract")

vim.cmd("cclose")
vim.api.nvim_set_current_buf(original_buf)
vim.api.nvim_buf_delete(bufnr, { force = true })
