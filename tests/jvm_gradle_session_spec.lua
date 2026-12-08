local H = require("tests.helpers")
local runner = H.gradle_runner()
local session = assert(runner.session, "missing JVM Gradle session test surface")
local tests = _G.__test_alternate

-- GIVEN: 같은 이름의 Gradle 프로젝트 두 개와 가짜 terminal, DAP, Neotest.
local base = vim.uv.fs_realpath(H.temp_root())
local original_buf = vim.api.nvim_get_current_buf()
local function project(parent)
    local root = base .. "/" .. parent .. "/shop"
    H.write(root .. "/settings.gradle", { "rootProject.name = 'shop'" })
    H.write(root .. "/build.gradle", { "plugins { id 'java' }" })
    H.gradlew(root)
    local file = H.write(root .. "/src/test/java/demo/CartTest.java", {
        "package demo;",
        "class CartTest {",
        "    @Test",
        "    void addsItem() {",
        "    }",
        "    @Test",
        "    void removesItem() {",
        "    }",
        "}",
    })
    return root, file
end
local root_a, file_a = project("team a")
local root_b, file_b = project("team-b")

local opened = {}
local original_open = session.terminal.open
session.terminal.open = function(cmd, cwd)
    local term = { buf = vim.api.nvim_create_buf(false, true), cmd = cmd, cwd = cwd, closed = false }
    function term:close()
        self.closed = true
    end
    table.insert(opened, term)
    return term
end
local function exit(term)
    vim.api.nvim_exec_autocmds("TermClose", { buffer = term.buf })
end

local neotest_calls = {}
local original_neotest = package.loaded.neotest
package.loaded.neotest = {
    run = {
        run_last = function()
            table.insert(neotest_calls, "run_last")
        end,
        stop = function()
            table.insert(neotest_calls, "stop")
        end,
    },
}
local dap_runs = {}
local original_dap = package.loaded.dap
package.loaded.dap = {
    run = function(config)
        table.insert(dap_runs, config)
    end,
}
local port_busy = false
local original_probe = session.probe.port_listening
session.probe.port_listening = function()
    return port_busy
end

local function edit(file, line)
    vim.cmd("edit " .. vim.fn.fnameescape(file))
    vim.bo.filetype = "java"
    vim.api.nvim_win_set_cursor(0, { line, 4 })
end

local function without_init_script(cmd)
    local args = {}
    local skip = false
    for _, arg in ipairs(cmd) do
        if skip then
            skip = false
        elseif arg == "--init-script" then
            skip = true
        else
            table.insert(args, arg)
        end
    end
    return args
end

local function init_script(cmd)
    for index, arg in ipairs(cmd) do
        if arg == "--init-script" then
            return cmd[index + 1]
        end
    end
end

local function act(action)
    local ui = H.capture_ui(function(items)
        return items[1]
    end)
    local ok, err = pcall(action)
    ui.restore()
    assert(ok, err)
    return ui
end

-- WHEN: A 에서 커서의 테스트를, B 에서 파일 전체를 실행한다.
edit(file_a, 4)
act(tests.run_nearest)
edit(file_b, 6)
act(tests.run_file)
local run_a, run_b = opened[1], opened[2]
H.assert_eq(run_a.cwd, root_a, "nearest run should use the root of its own buffer")
H.assert_eq(run_b.cwd, root_b, "file run should use the root of its own buffer")
exit(run_a)
exit(run_b)

-- THEN: Run Last 는 현재 버퍼 root 의 마지막 실행을 같은 task 와 필터로 다시 실행한다.
act(tests.run_last)
H.assert_eq(opened[3].cwd, root_b, "Run Last in B should rerun B")
H.assert_eq(
    without_init_script(opened[3].cmd),
    without_init_script(run_b.cmd),
    "Run Last should keep B's task and filter"
)

-- 커서가 다른 테스트로 옮겨가도 기록된 필터를 쓴다.
edit(file_a, 7)
vim.api.nvim_buf_set_lines(0, 0, 1, false, { "package demo; " })
act(tests.run_last)
H.assert_eq(vim.bo.modified, false, "Run Last should save the buffer so it does not test stale code")
H.assert_eq(opened[4].cwd, root_a, "Run Last in A should rerun A")
H.assert_eq(without_init_script(opened[4].cmd), without_init_script(run_a.cmd), "Run Last should keep A's test filter")
H.assert_eq(
    vim.tbl_contains(opened[4].cmd, "demo.CartTest.addsItem"),
    true,
    "Run Last should rerun the recorded test, not the test under the cursor"
)
H.assert_eq(vim.fn.filereadable(init_script(opened[4].cmd)), 1, "Run Last should use a fresh init script")
H.assert_eq(#neotest_calls, 0, "JVM Run Last should not fall through to Neotest")

-- 기록이 없는 버퍼는 기존 Neotest 어댑터의 Run Last 를 쓴다.
vim.cmd("edit " .. vim.fn.fnameescape(H.write(base .. "/other/main.go", { "package main" })))
act(tests.run_last)
H.assert_eq(neotest_calls, { "run_last" }, "non-JVM Run Last should use Neotest")

-- Gradle root 안이어도 JVM 파일이 아니면 그 언어의 Neotest 실행을 다시 돌린다.
local opened_before = #opened
vim.cmd("edit " .. vim.fn.fnameescape(H.write(base .. "/team a/shop/tools/main.go", { "package main" })))
act(tests.run_last)
H.assert_eq(#opened, opened_before, "a non-JVM buffer must not rerun the Gradle test of its root")
H.assert_eq(neotest_calls, { "run_last", "run_last" }, "non-JVM Run Last inside a Gradle root uses Neotest")

-- Stop 은 현재 버퍼 root 의 실행만 멈춘다.
edit(file_b, 4)
local ui = act(tests.stop)
H.assert_eq({ opened[3].closed, opened[4].closed }, { true, false }, "Stop in B must leave A running")
H.assert_eq(ui.notes[1].message:find("team-b/shop", 1, true) ~= nil, true, "Stop should say which project it stopped")

-- 실행 중인 프로젝트 밖에서는 하나뿐인 실행을 멈추고, 아무것도 없으면 Neotest 로 넘긴다.
vim.cmd("edit " .. vim.fn.fnameescape(base .. "/other/main.go"))
act(tests.stop)
H.assert_eq(opened[4].closed, true, "Stop outside a project should stop the only running project")
act(tests.stop)
H.assert_eq(neotest_calls, { "run_last", "run_last", "stop" }, "Stop with nothing running should use Neotest")

-- Watch 는 root 별로 켜고 끈다.
edit(file_a, 4)
act(tests.watch_file)
edit(file_b, 4)
act(tests.watch_file)
local watch_a, watch_b = opened[5], opened[6]
H.assert_eq({ watch_a.cwd, watch_b.cwd }, { root_a, root_b }, "each root should get its own watch")
H.assert_eq(vim.tbl_contains(watch_a.cmd, "--continuous"), true, "watch should run continuously")
edit(file_a, 4)
act(tests.watch_file)
H.assert_eq({ watch_a.closed, watch_b.closed }, { true, false }, "toggling watch in A must leave B's watch running")
H.assert_eq(#opened, 6, "toggling a running watch must not start another one")
edit(file_b, 4)
act(tests.watch_file)
H.assert_eq(watch_b.closed, true, "toggling watch in B should stop B's watch")

-- Debug fallback: 포트가 이미 열려 있으면 시작하지 않고 상태만 알린다.
port_busy = true
ui = act(function()
    session.debug({ nearest = true })
end)
H.assert_eq(#opened, 6, "debug must not start while the port is in use")
H.assert_eq(#dap_runs, 0, "debug must not attach to a listener it did not start")
H.assert_eq(ui.notes[1].message:find("5005", 1, true) ~= nil, true, "busy port should be reported")

-- 포트가 비어 있으면 실행하고, 이 실행의 준비 신호가 나온 뒤에만 attach 한다.
port_busy = false
act(function()
    session.debug({ nearest = true })
end)
local debug_term = opened[7]
H.assert_eq(vim.tbl_contains(debug_term.cmd, "--debug-jvm"), true, "debug run should start the JVM in debug mode")
port_busy = true
vim.wait(session.poll_ms * 3)
H.assert_eq(#dap_runs, 0, "an open port alone is not this run's ready signal")

-- 같은 포트는 한 번에 한 실행만 쓴다.
edit(file_a, 4)
ui = act(function()
    session.debug({ nearest = true })
end)
H.assert_eq(#opened, 7, "a second debug run must not start while one owns the port")
H.assert_eq(ui.notes[1].message:find("team-b/shop", 1, true) ~= nil, true, "the owning project should be named")

vim.api.nvim_buf_set_lines(debug_term.buf, 0, -1, false, { "Listening for transport dt_socket at address: 5005" })
vim.wait(session.poll_ms * 8, function()
    return #dap_runs == 1
end)
H.assert_eq(#dap_runs, 1, "debugger should attach once this run reports ready")
H.assert_eq({ dap_runs[1].request, dap_runs[1].port }, { "attach", 5005 }, "attach configuration")
exit(debug_term)

-- 취소된 실행 뒤에 도착한 준비 신호는 무시한다.
port_busy = false
act(function()
    session.debug({ nearest = true })
end)
local cancelled = opened[8]
exit(cancelled)
vim.api.nvim_buf_set_lines(cancelled.buf, 0, -1, false, { "Listening for transport dt_socket at address: 5005" })
port_busy = true
vim.wait(session.poll_ms * 4)
H.assert_eq(#dap_runs, 1, "a ready signal after cancellation must not attach")

-- Test 그룹의 Run Last 는 runner 진입점을 쓴다.
local run_last_source
for _, item in ipairs(require("config.keymaps").definitions.test) do
    if item[1] == "<leader>tl" then
        run_last_source = item
    end
end
H.assert_eq(run_last_source.desc, "Run Last (same scope)", "<leader>tl should describe its scope")

session.terminal.open = original_open
session.probe.port_listening = original_probe
package.loaded.neotest = original_neotest
package.loaded.dap = original_dap
vim.api.nvim_set_current_buf(original_buf)
for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    if bufnr ~= original_buf and vim.api.nvim_buf_get_name(bufnr):find(base, 1, true) then
        vim.api.nvim_buf_delete(bufnr, { force = true })
    end
end
vim.fn.delete(base, "rf")
