-- Neotest 가 테스트별 gutter 표시, 진단, 요약, DAP 실행을 소유한다.
-- Java, Go, Python, Rust adapter 를 함께 등록해서 어떤 언어 버퍼가 먼저
-- 로드되어도 테스트 keymap 동작이 달라지지 않게 한다.
--
-- Nix host 에서는 tonys-nix 가 home.file symlink 로 제공하는 JUnit
-- Platform Console Standalone JAR 를 neotest-java 가 사용한다.

local M = {}

-- 테스트 terminal 은 public test keymap, Gradle runner, DAP handoff,
-- alternate-file helper 가 하나의 세로 기능 묶음으로 수렴하도록 이 파일 안에 둔다.
-- 다른 호출자가 안정적인 module 경계를 요구하기 전까지는 평범한 function 으로 둔다.

local terminal = {}

-- 실행은 Gradle root 단위로 추적한다. 두 프로젝트를 함께 열어도 정지, watch,
-- 재실행이 다른 프로젝트의 실행을 건드리지 않는다.
local terminals = {}
local watch_terminals = {}
local TEST_TERMINAL_HEIGHT_RATIO = 0.45
local TEST_PICKER_PREVIEW_CONTEXT_BEFORE = 3
local TEST_PICKER_PREVIEW_CONTEXT_AFTER = 3
local TEST_PICKER_PREVIEW_MAX_LINES = 80
local JVM_DEBUG_ATTACH_PORT = 5005
local JVM_DEBUG_ATTACH_TIMEOUT_MS = 30000
local JVM_DEBUG_ATTACH_POLL_MS = 250
local JVM_DEBUG_READY_SIGNAL = "Listening for transport dt_socket at address: " .. JVM_DEBUG_ATTACH_PORT

local function bottom(buf)
    vim.schedule(function()
        if not vim.api.nvim_buf_is_valid(buf) then
            return
        end
        for _, win in ipairs(vim.fn.win_findbuf(buf)) do
            if vim.api.nvim_win_is_valid(win) then
                vim.api.nvim_win_call(win, function()
                    vim.cmd("normal! G")
                end)
            end
        end
    end)
end

local function forget(term)
    local run = terminals[term]
    terminals[term] = nil
    if run and watch_terminals[run.root] == term then
        watch_terminals[run.root] = nil
    end
end

local function track(term, opts)
    opts = opts or {}
    if not (term and term.buf and vim.api.nvim_buf_is_valid(term.buf)) then
        return term
    end

    terminals[term] = { root = opts.root }
    bottom(term.buf)
    vim.api.nvim_create_autocmd("TermClose", {
        buffer = term.buf,
        once = true,
        callback = function()
            local status = tonumber(vim.v.event.status) or 0
            bottom(term.buf)
            forget(term)
            if opts.init_script then
                pcall(vim.fn.delete, opts.init_script)
            end
            if opts.notify_result then
                local level = status == 0 and vim.log.levels.INFO or vim.log.levels.ERROR
                vim.notify(status == 0 and "Java tests passed" or ("Java tests failed: exit " .. status), level)
            end
        end,
    })
    return term
end

local function close(term)
    if not (term and term.buf and vim.api.nvim_buf_is_valid(term.buf)) then
        return
    end

    local job = vim.b[term.buf].terminal_job_id
    if job then
        pcall(vim.fn.jobstop, job)
    end
    if term.close then
        pcall(function()
            term:close()
        end)
        return
    end
    vim.api.nvim_buf_delete(term.buf, { force = true })
end

-- 실행 중인 root 목록. 정지 대상을 고를 때 쓴다.
function terminal.roots()
    local seen, roots = {}, {}
    for _, run in pairs(terminals) do
        if run.root and not seen[run.root] then
            seen[run.root] = true
            table.insert(roots, run.root)
        end
    end
    table.sort(roots)
    return roots
end

function terminal.is_running(term)
    return terminals[term] ~= nil
end

function terminal.stop(root)
    local stopped = false
    for term, run in pairs(terminals) do
        if run.root == root then
            stopped = true
            close(term)
            forget(term)
        end
    end
    return stopped
end

function terminal.open(cmd, cwd)
    if _G.Snacks and Snacks.terminal then
        return Snacks.terminal.open(cmd, {
            cwd = cwd,
            interactive = false,
            win = {
                position = "bottom",
                height = TEST_TERMINAL_HEIGHT_RATIO,
            },
        })
    end

    vim.cmd("botright split")
    vim.fn.termopen(cmd, { cwd = cwd })
    return { buf = vim.api.nvim_get_current_buf() }
end

function terminal.run(cmd, cwd, opts)
    opts = vim.tbl_extend("force", opts or {}, { root = cwd })
    return track(terminal.open(cmd, cwd), opts)
end

function terminal.toggle_watch(cmd, cwd, opts)
    local watching = watch_terminals[cwd]
    if watching and watching.buf and vim.api.nvim_buf_is_valid(watching.buf) then
        close(watching)
        forget(watching)
        vim.notify("Java test watch stopped: " .. vim.fn.fnamemodify(cwd, ":~"), vim.log.levels.INFO)
        return
    end

    watch_terminals[cwd] = terminal.run(cmd, cwd, opts)
end

-- JVM Gradle runner 는 project discovery, test discovery, command argv 구성,
-- terminal 실행, watch mode, debug attach 를 소유한다.
-- 테스트는 별도 DSL 대신 같은 위험 축으로 이 section 들을 검증한다.

local jvm_gradle = {}

local function get_gradle_root_from(filename)
    return vim.fs.root(
        filename,
        { "settings.gradle", "settings.gradle.kts", "build.gradle", "build.gradle.kts", "gradlew" }
    )
end

local function get_gradle_settings_root_from(filename)
    return vim.fs.root(filename, { "settings.gradle", "settings.gradle.kts", "gradlew" })
        or get_gradle_root_from(filename)
end

local function find_build_root_from(filename, stop_dir)
    local dir = vim.fn.fnamemodify(filename, ":p:h")
    while dir and dir ~= "" do
        if vim.fn.filereadable(dir .. "/build.gradle") == 1 or vim.fn.filereadable(dir .. "/build.gradle.kts") == 1 then
            return dir
        end
        if dir == stop_dir then
            return stop_dir
        end
        local parent = vim.fs.dirname(dir)
        if parent == dir then
            return stop_dir
        end
        dir = parent
    end
    return stop_dir
end

local function gradle_test_task(root, module_dir)
    if module_dir == root then
        return "test"
    end
    local rel = module_dir:sub(#root + 2)
    return ":" .. rel:gsub("/", ":") .. ":test"
end

local function gradle_clean_test_task(test_task)
    return test_task == "test" and "cleanTest" or test_task:gsub(":test$", ":cleanTest")
end

local function gradle_cmd(root, ...)
    local cmd = (vim.fn.filereadable(root .. "/gradlew") == 1) and { "./gradlew" } or { "gradle" }
    vim.list_extend(cmd, { ... })
    return cmd
end

local function gradle_project_probe_script()
    local path = vim.fn.tempname() .. ".gradle"
    vim.fn.writefile({
        "gradle.projectsEvaluated {",
        "    allprojects { project ->",
        "        if (project.tasks.findByName('test') != null) {",
        '            println("__NVIM_GRADLE_PROJECT__\t${project.path}\t${project.projectDir.absolutePath}")',
        "            def sourceSets = project.extensions.findByName('sourceSets')",
        "            def testSourceSet = sourceSets?.findByName('test')",
        "            testSourceSet?.allSource?.srcDirs?.each { dir ->",
        "                if (dir.exists()) {",
        '                    println("__NVIM_GRADLE_TEST_SOURCE__\t${project.path}\t${dir.absolutePath}")',
        "                }",
        "            }",
        "        }",
        "    }",
        "}",
    }, path)
    return path
end

local gradle_project_cache = {}
local cache_invalidation_started = false

local function clear_gradle_project_cache()
    gradle_project_cache = {}
end

local function setup_cache_invalidation()
    if cache_invalidation_started then
        return
    end
    cache_invalidation_started = true

    vim.api.nvim_create_autocmd("BufWritePost", {
        pattern = {
            "settings.gradle",
            "settings.gradle.kts",
            "build.gradle",
            "build.gradle.kts",
            "gradle.properties",
        },
        callback = clear_gradle_project_cache,
    })
end

local function normalize_path(path)
    local normalized = vim.fn.fnamemodify(path, ":p"):gsub("/$", "")
    return vim.fs.normalize(normalized)
end

local function path_is_inside(parent, child)
    parent = normalize_path(parent)
    child = normalize_path(child)
    return child == parent or vim.startswith(child, parent .. "/")
end

local function gradle_test_projects(root)
    if gradle_project_cache[root] ~= nil then
        return gradle_project_cache[root]
    end

    local script = gradle_project_probe_script()
    -- wrapper 는 root 기준 상대 경로다. Neovim 의 cwd 가 다른 프로젝트여도 이 root 의
    -- Gradle 을 실행하도록 cwd 를 명시한다.
    local ok, probe = pcall(function()
        local cmd = gradle_cmd(root, "-q", "--init-script", script, "help", "--console=plain")
        return vim.system(cmd, { cwd = root, text = true }):wait()
    end)
    pcall(vim.fn.delete, script)
    local lines = ok and vim.split(probe.stdout or "", "\n", { plain = true, trimempty = true }) or {}

    if not ok or probe.code ~= 0 then
        gradle_project_cache[root] = false
        return nil
    end

    local projects = {}
    local project_by_path = {}
    for _, line in ipairs(lines) do
        local parts = vim.split(line, "\t", { plain = true })
        if parts[1] == "__NVIM_GRADLE_PROJECT__" and parts[2] and parts[3] then
            local project_path = parts[2]
            local project_dir = parts[3]
            local project = {
                dir = normalize_path(project_dir),
                task = project_path == ":" and "test" or (project_path .. ":test"),
                source_dirs = {},
            }
            project_by_path[project_path] = project
            table.insert(projects, project)
        elseif parts[1] == "__NVIM_GRADLE_TEST_SOURCE__" and parts[2] and parts[3] then
            local project = project_by_path[parts[2]]
            if project then
                table.insert(project.source_dirs, normalize_path(parts[3]))
            end
        end
    end
    table.sort(projects, function(left, right)
        return #left.dir > #right.dir
    end)

    gradle_project_cache[root] = projects
    return projects
end

local function gradle_project_for_file(root, file)
    local projects = gradle_test_projects(root) or {}
    for _, project in ipairs(projects) do
        for _, source_dir in ipairs(project.source_dirs or {}) do
            if path_is_inside(source_dir, file) then
                return project
            end
        end
    end

    for _, project in ipairs(projects) do
        if path_is_inside(project.dir, file) then
            return project
        end
    end

    local module_dir = find_build_root_from(file, root)
    return {
        dir = module_dir,
        task = gradle_test_task(root, module_dir),
    }
end

local function get_jvm_package(file)
    for _, line in ipairs(vim.fn.readfile(file)) do
        local pkg = line:match("^%s*package%s+([%w_%.]+)%s*;?%s*$")
        if pkg then
            return pkg
        end
    end
    return nil
end

local function get_jvm_class(file)
    local pkg = get_jvm_package(file)
    local class = vim.fn.fnamemodify(file, ":t:r")
    return pkg and (pkg .. "." .. class) or class
end

local function gradle_test_init_script()
    local path = vim.fn.tempname() .. ".gradle"
    vim.fn.writefile({
        "allprojects {",
        "    tasks.withType(org.gradle.api.tasks.testing.Test).configureEach {",
        "        testLogging {",
        '            events "passed", "failed", "skipped", "standardOut", "standardError"',
        "            showStandardStreams = true",
        '            exceptionFormat = "full"',
        "            showExceptions = true",
        "            showCauses = true",
        "            showStackTraces = true",
        "        }",
        "    }",
        "}",
    }, path)
    return path
end

local java_non_methods = {
    ["if"] = true,
    ["for"] = true,
    ["while"] = true,
    ["switch"] = true,
    ["catch"] = true,
    ["try"] = true,
    synchronized = true,
}

local java_test_annotations = {
    Test = true,
    ParameterizedTest = true,
    RepeatedTest = true,
    TestFactory = true,
    TestTemplate = true,
}

local function jvm_test_annotation(line)
    local annotation = line:match("^%s*@([%w_%.]+)")
    return annotation and java_test_annotations[annotation:match("([%w_]+)$")] == true
end

local function kotlin_class_name(line)
    return line:match("^%s*[%w_%s]*class%s+([%w_]+)")
end

local function kotlin_method_name(line)
    return line:match("^%s*[%w_%s]*fun%s+`([^`]+)`%s*%(") or line:match("^%s*[%w_%s]*fun%s+([%w_]+)%s*%(")
end

local function annotated_kotlin_method_name(line)
    if not jvm_test_annotation(line) then
        return nil
    end
    local rest = line:match("^%s*@[%w_%.]+%b()%s*(.*)$") or line:match("^%s*@[%w_%.]+%s+(.*)$")
    return rest and kotlin_method_name(rest) or nil
end

local function is_jvm_filetype()
    return vim.bo.filetype == "java" or vim.bo.filetype == "kotlin"
end

local function has_java_test_annotation(row)
    for prev = row - 1, 1, -1 do
        local line = vim.api.nvim_buf_get_lines(0, prev - 1, prev, false)[1] or ""
        local annotation = line:match("^%s*@([%w_%.]+)")
        if annotation then
            if jvm_test_annotation(line) then
                return true
            end
        elseif not line:match("^%s*$") then
            return false
        end
    end
    return false
end

local java_discovery_adapter

local function get_java_discovery_adapter()
    if not java_discovery_adapter then
        java_discovery_adapter = require("neotest-java")({ disable_update_notifications = true })
    end
    return java_discovery_adapter
end

local function display_path(root, file)
    return path_is_inside(root, file) and file:sub(#normalize_path(root) + 2) or file
end

local function java_test_files(root)
    local files = {}
    local seen = {}
    for _, project in ipairs(gradle_test_projects(root) or {}) do
        for _, source_dir in ipairs(project.source_dirs or {}) do
            for _, pattern in ipairs({ "/**/*.java", "/**/*.kt" }) do
                for _, file in ipairs(vim.fn.glob(source_dir .. pattern, false, true)) do
                    if not seen[file] then
                        seen[file] = true
                        table.insert(files, file)
                    end
                end
            end
        end
    end
    if #files == 0 then
        files = vim.fn.glob(root .. "/**/src/test/java/**/*.java", false, true)
        vim.list_extend(files, vim.fn.glob(root .. "/**/src/test/kotlin/**/*.kt", false, true))
    end
    table.sort(files)
    return files
end

local function java_file_metadata(root, files)
    local metadata = {}
    for _, file in ipairs(files) do
        local project = gradle_project_for_file(root, file)
        metadata[file] = {
            package = get_jvm_package(file),
            display_path = display_path(root, file),
            task = project.task,
            module_dir = project.dir,
        }
    end
    return metadata
end

local function item_from_neotest_node(metadata, node)
    local pos = node:data()
    if pos.type ~= "test" then
        return nil
    end

    local namespace = node:parent() and node:parent():data()
    if not (namespace and namespace.name) then
        return nil
    end

    local meta = metadata[pos.path]
    if not meta then
        return nil
    end

    local pkg = meta.package
    local fqcn = pkg and (pkg .. "." .. namespace.name) or namespace.name
    local line = pos.range and pos.range[1] and (pos.range[1] + 1) or 1

    return {
        text = string.format("%s  %s.%s  %s:%d", meta.task, fqcn, pos.name, meta.display_path, line),
        file = pos.path,
        line = line,
        pos = { line, 0 },
        fqcn = fqcn,
        method = pos.name,
        filter = fqcn .. "." .. pos.name,
        module_dir = meta.module_dir,
        task = meta.task,
    }
end

local function discover_java_tests(_, files, metadata)
    local items = {}
    local adapter = get_java_discovery_adapter()
    for _, file in ipairs(files) do
        if not file:match("%.kt$") then
            local ok, tree = pcall(adapter.discover_positions, file)
            if ok and tree then
                for _, node in tree:iter_nodes() do
                    local item = item_from_neotest_node(metadata, node)
                    if item then
                        table.insert(items, item)
                    end
                end
            end
        end
    end
    return items
end

local function kotlin_test_item(file, line_number, class_name, method, meta)
    local pkg = meta.package or get_jvm_package(file)
    local fqcn = pkg and (pkg .. "." .. class_name) or class_name
    return {
        text = string.format("%s  %s.%s  %s:%d", meta.task, fqcn, method, meta.display_path, line_number),
        file = file,
        line = line_number,
        pos = { line_number, 0 },
        fqcn = fqcn,
        method = method,
        filter = fqcn .. "." .. method,
        module_dir = meta.module_dir,
        task = meta.task,
    }
end

local function discover_kotlin_tests(files, metadata)
    local items = {}
    for _, file in ipairs(files) do
        if file:match("%.kt$") then
            local meta = metadata[file]
            local class_name
            local has_test_annotation = false
            for line_number, line in ipairs(vim.fn.readfile(file)) do
                local declared_class = kotlin_class_name(line)
                if declared_class then
                    class_name = declared_class
                end

                local annotation = line:match("^%s*@([%w_%.]+)")
                if annotation then
                    has_test_annotation = jvm_test_annotation(line)
                    local method = annotated_kotlin_method_name(line)
                    if method and class_name and meta then
                        table.insert(items, kotlin_test_item(file, line_number, class_name, method, meta))
                        has_test_annotation = false
                    end
                else
                    local method = kotlin_method_name(line)
                    if method and has_test_annotation and class_name and meta then
                        table.insert(items, kotlin_test_item(file, line_number, class_name, method, meta))
                    end
                    if method or not line:match("^%s*$") then
                        has_test_annotation = false
                    end
                end
            end
        end
    end
    return items
end

local function discover_jvm_tests(root, files, metadata)
    local items = discover_java_tests(root, files, metadata)
    vim.list_extend(items, discover_kotlin_tests(files, metadata))
    table.sort(items, function(left, right)
        if left.file == right.file then
            return left.line < right.line
        end
        return left.file < right.file
    end)
    return items
end

local function filetype_from_test_file(file)
    return file:match("%.kt$") and "kotlin" or "java"
end

local function count_braces(line)
    local opens = select(2, line:gsub("{", ""))
    local closes = select(2, line:gsub("}", ""))
    return opens, closes
end

local function test_preview_start(lines, line)
    local start = line
    for current = line - 1, 1, -1 do
        local text = lines[current] or ""
        if text:match("^%s*@") or (current == start - 1 and text:match("^%s*$")) then
            start = current
        else
            break
        end
    end
    return start
end

local function test_preview_end(lines, start, fallback_end)
    local depth = 0
    local saw_body = false
    for current = start, #lines do
        local opens, closes = count_braces(lines[current] or "")
        depth = depth + opens - closes
        saw_body = saw_body or opens > 0
        if saw_body and depth <= 0 then
            return current
        end
        if not saw_body and current >= fallback_end then
            return fallback_end
        end
    end
    return math.min(fallback_end, #lines)
end

local function next_test_line(item, methods)
    local next_line
    for _, candidate in ipairs(methods) do
        if candidate.file == item.file and candidate.line > item.line then
            next_line = not next_line and candidate.line or math.min(next_line, candidate.line)
        end
    end
    return next_line
end

local function test_preview_text(item, methods)
    local ok, lines = pcall(vim.fn.readfile, item.file)
    if not ok or #lines == 0 then
        return nil
    end

    local next_line = next_test_line(item, methods)
    local fallback_end = math.min((next_line and next_line - 1 or item.line + TEST_PICKER_PREVIEW_MAX_LINES), #lines)
    local body_start = test_preview_start(lines, item.line)
    local body_finish = test_preview_end(lines, body_start, fallback_end)
    local start = math.max(1, body_start - TEST_PICKER_PREVIEW_CONTEXT_BEFORE)
    local finish = math.min(fallback_end, body_finish + TEST_PICKER_PREVIEW_CONTEXT_AFTER)
    local header = ("// === %s  %s  %s:%d ==="):format(item.task, item.filter, item.file, item.line)
    local footer = ("// === end %s ==="):format(item.filter)
    local preview = { header }
    vim.list_extend(preview, vim.list_slice(lines, start, finish))
    table.insert(preview, footer)
    return table.concat(preview, "\n")
end

local function attach_test_previews(methods)
    for _, item in ipairs(methods) do
        item.preview = {
            text = test_preview_text(item, methods) or item.text,
            ft = filetype_from_test_file(item.file),
            loc = false,
        }
    end
    return methods
end

local function kotlin_test_method_at_line(line, row)
    local inline_test = annotated_kotlin_method_name(line)
    if inline_test then
        return inline_test
    end

    local name = kotlin_method_name(line)
    if name and has_java_test_annotation(row) then
        return name
    end
    return name and false or nil
end

local function java_test_method_at_line(line, row)
    local signature = line:match("^(.-)%s*{%s*$")
    local before_params = signature and signature:match("^(.-)%s*%(")
    local name = before_params and before_params:match("([^%s]+)$")
    if not (before_params and name) then
        return nil
    end
    if java_non_methods[name] or name:find(".", 1, true) then
        return nil
    end
    return has_java_test_annotation(row) and name or false
end

local function get_jvm_method_at_cursor()
    local filetype = vim.bo.filetype
    for row = vim.api.nvim_win_get_cursor(0)[1], 1, -1 do
        local line = vim.api.nvim_buf_get_lines(0, row - 1, row, false)[1] or ""
        local method = filetype == "kotlin" and kotlin_test_method_at_line(line, row)
            or java_test_method_at_line(line, row)
        if method ~= nil then
            return method
        end
    end
    return nil
end

local function java_gradle_filters(file, opts)
    local fqcn = get_jvm_class(file)
    if opts.filters then
        local filters = {}
        for _, method in ipairs(opts.filters) do
            table.insert(filters, fqcn .. "." .. method)
        end
        return filters
    end

    local method = opts.nearest and get_jvm_method_at_cursor() or nil
    return { method and (fqcn .. "." .. method) or fqcn }
end

local function grouped_java_items(items)
    local groups = {}
    local order = {}
    for _, item in ipairs(items) do
        if not groups[item.task] then
            groups[item.task] = {}
            table.insert(order, item.task)
        end
        table.insert(groups[item.task], item)
    end
    table.sort(order)
    return groups, order
end

local function append_gradle_flags(cmd, opts)
    opts = opts or {}
    if opts.rerun then
        table.insert(cmd, "--rerun-tasks")
    end
    if opts.verbose then
        table.insert(cmd, "--info")
    end
    if opts.debug then
        table.insert(cmd, "--debug-jvm")
    end
    if opts.watch then
        table.insert(cmd, "--continuous")
    end
    table.insert(cmd, "--console=plain")
end

local function build_gradle_test_commands(opts)
    opts = opts or {}
    local file = opts.file or vim.api.nvim_buf_get_name(0)
    local root = opts.root or get_gradle_settings_root_from(vim.fn.fnamemodify(file, ":h"))
    if not root then
        return nil
    end

    local init_script = opts.init_script or gradle_test_init_script()
    local commands = {}
    if opts.items then
        local groups, order = grouped_java_items(opts.items)
        for _, task in ipairs(order) do
            local cmd = gradle_cmd(root, "--init-script", init_script, task)
            for _, item in ipairs(groups[task]) do
                vim.list_extend(cmd, { "--tests", item.filter })
            end
            append_gradle_flags(cmd, vim.tbl_extend("force", opts, { rerun = true }))
            table.insert(commands, cmd)
        end
    else
        local test_task = gradle_project_for_file(root, file).task
        local cmd = gradle_cmd(root, "--init-script", init_script)
        vim.list_extend(cmd, { gradle_clean_test_task(test_task), test_task })
        for _, filter in ipairs(java_gradle_filters(file, opts)) do
            vim.list_extend(cmd, { "--tests", filter })
        end
        append_gradle_flags(cmd, opts)
        table.insert(commands, cmd)
    end

    return commands, root, init_script
end

local function build_gradle_debug_commands(opts)
    opts = vim.tbl_extend("force", opts or {}, { debug = true })
    local commands, root, init_script = build_gradle_test_commands(opts)
    if not commands then
        return nil
    end

    return commands, root, init_script
end

local function shell_command(cmd)
    local parts = {}
    for _, part in ipairs(cmd) do
        table.insert(parts, vim.fn.shellescape(part))
    end
    return table.concat(parts, " ")
end

local function combined_command(commands)
    if #commands == 1 then
        return commands[1]
    end

    local shell_commands = {}
    for _, cmd in ipairs(commands) do
        table.insert(shell_commands, shell_command(cmd))
    end
    return { "sh", "-lc", table.concat(shell_commands, " && ") }
end

local last_runs = {}

local function run_java_gradle_test(opts)
    opts = opts or {}
    if not opts.items and vim.bo.modified then
        vim.cmd("write")
    end

    local commands, root, init_script = build_gradle_test_commands(opts)
    if not commands then
        require("neotest").run.run()
        return
    end

    local cmd = combined_command(commands)
    if opts.watch then
        terminal.toggle_watch(cmd, root, { init_script = init_script })
        return
    end

    -- 재실행은 커서가 아니라 이 시점에 확정한 task 와 필터를 쓴다.
    last_runs[root] = { commands = commands, init_script = init_script }
    terminal.run(cmd, root, { init_script = init_script, notify_result = true })
end

local function current_gradle_root()
    local file = vim.api.nvim_buf_get_name(0)
    if file == "" then
        return nil
    end
    return get_gradle_settings_root_from(vim.fn.fnamemodify(file, ":h"))
end

-- init script 는 실행이 끝나면 지워지므로 재실행마다 새로 만들어 같은 argv 에 끼운다.
local function rerun_last_gradle_test(root)
    -- 첫 실행과 같이 저장부터 한다. 저장하지 않으면 고친 코드가 아니라 디스크의 코드를 테스트한다.
    if vim.bo.modified and vim.bo.buftype == "" and vim.api.nvim_buf_get_name(0) ~= "" then
        vim.cmd("write")
    end

    local last = last_runs[root]
    local init_script = gradle_test_init_script()
    local commands = vim.deepcopy(last.commands)
    for _, cmd in ipairs(commands) do
        for index, arg in ipairs(cmd) do
            if arg == last.init_script then
                cmd[index] = init_script
            end
        end
    end
    last_runs[root] = { commands = commands, init_script = init_script }
    terminal.run(combined_command(commands), root, { init_script = init_script, notify_result = true })
end

local probe = {}

function probe.port_listening(port)
    if vim.fn.executable("lsof") ~= 1 then
        return false
    end

    local output = vim.fn.systemlist({ "lsof", "-nP", "-iTCP:" .. port, "-sTCP:LISTEN", "-Fp" })
    return vim.v.shell_error == 0 and not vim.tbl_isempty(output)
end

-- fallback 은 고정 포트를 쓰므로 한 번에 한 실행만 점유한다.
local debug_run

local function debug_run_is_alive(run)
    return run ~= nil and debug_run == run and terminal.is_running(run.term)
end

local function debug_run_is_ready(run)
    local buf = run.term.buf
    if not (buf and vim.api.nvim_buf_is_valid(buf)) then
        return false
    end
    for _, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
        if line:find(JVM_DEBUG_READY_SIGNAL, 1, true) then
            return true
        end
    end
    return false
end

-- 열린 포트만으로는 누구의 JVM 인지 알 수 없다. 이 실행의 terminal 이 살아 있고
-- Gradle 이 준비 신호를 출력한 뒤에만 attach 한다. 취소나 종료 뒤의 신호는 버린다.
local function attach_debugger(run)
    local started_at = vim.uv.now()

    local function poll()
        if not debug_run_is_alive(run) then
            return
        end

        if debug_run_is_ready(run) and probe.port_listening(JVM_DEBUG_ATTACH_PORT) then
            require("dap").run({
                type = "java",
                request = "attach",
                name = "Debug Gradle Test",
                hostName = "127.0.0.1",
                port = JVM_DEBUG_ATTACH_PORT,
            })
            return
        end

        if vim.uv.now() - started_at >= JVM_DEBUG_ATTACH_TIMEOUT_MS then
            vim.notify(
                ("Java debug port %d did not open within %ds"):format(
                    JVM_DEBUG_ATTACH_PORT,
                    JVM_DEBUG_ATTACH_TIMEOUT_MS / 1000
                ),
                vim.log.levels.ERROR
            )
            return
        end

        vim.defer_fn(poll, JVM_DEBUG_ATTACH_POLL_MS)
    end

    poll()
end

local function run_java_gradle_debug_test(opts)
    opts = opts or {}
    if opts.items and #opts.items ~= 1 then
        vim.notify("Debug one JVM test at a time", vim.log.levels.WARN)
        return
    end
    if debug_run_is_alive(debug_run) then
        vim.notify(
            ("Gradle debug for %s already owns port %d. Stop it first (<leader>tq)."):format(
                vim.fn.fnamemodify(debug_run.root, ":~"),
                JVM_DEBUG_ATTACH_PORT
            ),
            vim.log.levels.WARN
        )
        return
    end
    if probe.port_listening(JVM_DEBUG_ATTACH_PORT) then
        vim.notify(
            ("Port %d is already in use, so Gradle debug was not started. "):format(JVM_DEBUG_ATTACH_PORT)
                .. "Attach to that JVM with <leader>dra, or stop it and retry.",
            vim.log.levels.WARN
        )
        return
    end
    if not opts.items and vim.bo.modified then
        vim.cmd("write")
    end

    local commands, root, init_script = build_gradle_debug_commands(opts)
    if not commands then
        require("neotest").run.run({ strategy = "dap" })
        return
    end
    if #commands ~= 1 then
        vim.notify("Debug one JVM test task at a time", vim.log.levels.WARN)
        return
    end

    debug_run = { root = root }
    debug_run.term = terminal.run(commands[1], root, { init_script = init_script })
    attach_debugger(debug_run)
end

local function open_jvm_test_picker(root, methods)
    if #methods == 0 then
        vim.notify("No JVM tests found", vim.log.levels.INFO)
        return
    end

    if not (_G.Snacks and Snacks.picker) then
        vim.ui.select(methods, {
            prompt = "JVM test method",
            format_item = function(item)
                return item.method
            end,
        }, function(item)
            if item then
                run_java_gradle_test({ root = root, items = { item } })
            end
        end)
        return
    end

    Snacks.picker({
        title = "JVM Tests",
        items = attach_test_previews(methods),
        format = "text",
        preview = "preview",
        matcher = { sort = false },
        confirm = function(picker, item)
            local selected = picker:selected({ fallback = true })
            picker:close()
            if #selected == 0 and item then
                selected = { item }
            end
            local items = {}
            for _, selected_item in ipairs(selected) do
                table.insert(items, selected_item)
            end
            if #items > 0 then
                run_java_gradle_test({ root = root, items = items })
            end
        end,
    })
end

function jvm_gradle.pick_java_tests()
    if not is_jvm_filetype() then
        require("neotest").run.run(vim.fn.expand("%"))
        return
    end

    local file = vim.api.nvim_buf_get_name(0)
    local root = get_gradle_settings_root_from(vim.fn.fnamemodify(file, ":h"))
    if not root then
        require("neotest").run.run(vim.fn.expand("%"))
        return
    end

    if vim.bo.modified then
        vim.cmd("write")
    end

    local files = java_test_files(root)
    local metadata = java_file_metadata(root, files)
    require("nio").run(function()
        local methods = discover_jvm_tests(root, files, metadata)
        vim.schedule(function()
            open_jvm_test_picker(root, methods)
        end)
    end)
end

jvm_gradle.pick_jvm_tests = jvm_gradle.pick_java_tests

-- 현재 버퍼의 프로젝트 실행을 멈춘다. 프로젝트 밖에서는 하나뿐이면 그것을,
-- 여러 개면 고르게 한다. Gradle 실행이 없으면 Neotest 실행을 멈춘다.
function jvm_gradle.stop()
    local roots = terminal.roots()
    if #roots == 0 then
        require("neotest").run.stop()
        return
    end

    local function stop(root)
        if root and terminal.stop(root) then
            vim.notify("Java test process stopped: " .. vim.fn.fnamemodify(root, ":~"), vim.log.levels.INFO)
        end
    end

    local current = current_gradle_root()
    if current and vim.tbl_contains(roots, current) then
        stop(current)
    elseif #roots == 1 then
        stop(roots[1])
    else
        vim.ui.select(roots, {
            prompt = "Stop Java tests in",
            format_item = function(root)
                return vim.fn.fnamemodify(root, ":~")
            end,
        }, stop)
    end
end

-- 현재 버퍼 프로젝트의 마지막 Gradle 실행을 같은 범위로 다시 실행한다.
-- JVM 버퍼가 아니거나 기록이 없으면 Neotest 어댑터의 Run Last 를 쓴다.
function jvm_gradle.run_last()
    local root = is_jvm_filetype() and current_gradle_root() or nil
    if root and last_runs[root] then
        rerun_last_gradle_test(root)
        return
    end

    require("neotest").run.run_last()
end

function jvm_gradle.debug_test()
    if not is_jvm_filetype() then
        require("neotest").run.run({ strategy = "dap" })
        return
    end

    if vim.bo.filetype == "java" and require("plugins.core.debugger").has_java_test() then
        local ok, err = pcall(function()
            require("jdtls").test_nearest_method()
        end)
        if ok then
            return
        end
        vim.notify("JDT LS test debug failed; falling back to Gradle attach: " .. tostring(err), vim.log.levels.WARN)
    end

    run_java_gradle_debug_test({ nearest = true })
end

function jvm_gradle.run_nearest_verbose()
    if not is_jvm_filetype() then
        require("neotest").run.run()
        return
    end

    run_java_gradle_test({ nearest = true, verbose = true })
end

function jvm_gradle.run_nearest()
    if not is_jvm_filetype() then
        require("neotest").run.run()
        return
    end

    run_java_gradle_test({ nearest = true })
end

function jvm_gradle.run_file()
    if not is_jvm_filetype() then
        require("neotest").run.run(vim.fn.expand("%"))
        return
    end

    run_java_gradle_test()
end

function jvm_gradle.watch_file()
    if not is_jvm_filetype() then
        require("neotest").watch.toggle(vim.fn.expand("%"))
        return
    end

    run_java_gradle_test({ watch = true })
end

jvm_gradle._test = {
    build_gradle_test_commands = build_gradle_test_commands,
    build_gradle_debug_commands = build_gradle_debug_commands,
    combined_command = combined_command,
    clear_gradle_project_cache = clear_gradle_project_cache,
    attach_test_previews = attach_test_previews,
    discover_kotlin_tests = discover_kotlin_tests,
    session = {
        terminal = terminal,
        probe = probe,
        poll_ms = JVM_DEBUG_ATTACH_POLL_MS,
        debug = run_java_gradle_debug_test,
    },
}

setup_cache_invalidation()

-- Alternate-file template 은 재사용 project generator 가 아니라 같은 test workflow
-- keymap 표면에 속하므로 이 파일 안에 둔다.

local alternate_templates = {}

local function derive_java_package(filename)
    local rel = filename:match("/src/[^/]+/java/(.*)/[^/]+%.java$")
        or filename:match("/src/[^/]+/kotlin/(.*)/[^/]+%.kt$")
    return rel and rel:gsub("/", ".") or ""
end

local function derive_class_name(filename)
    return vim.fn.fnamemodify(filename, ":t:r")
end

local function go_package(filename)
    -- 같은 디렉터리의 기존 Go package 선언이 있으면 그대로 재사용한다.
    local dir = vim.fn.fnamemodify(filename, ":h")
    for _, sibling in ipairs(vim.fn.glob(dir .. "/*.go", false, true)) do
        if sibling ~= filename then
            for _, line in ipairs(vim.fn.readfile(sibling, "", 20)) do
                local pkg = line:match("^package%s+([%w_]+)")
                if pkg then
                    return pkg
                end
            end
        end
    end
    return vim.fn.fnamemodify(dir, ":t")
end

local function lua_module_name(filename)
    return vim.fn.fnamemodify(filename, ":t:r"):gsub("%-", "_")
end

local templates = {
    java = function(filename)
        local pkg = derive_java_package(filename)
        local class = derive_class_name(filename)
        return {
            "package " .. pkg .. ";",
            "",
            "import org.junit.jupiter.api.Test;",
            "import org.junit.jupiter.api.DisplayName;",
            "",
            "class " .. class .. " {",
            "",
            "    @Test",
            '    @DisplayName("테스트코드명")',
            "    void 테스트코드명() {",
            "        // GIVEN",
            "        // WHEN",
            "        // THEN",
            "    }",
            "}",
            "",
        }
    end,
    kt = function(filename)
        local pkg = derive_java_package(filename)
        local class = derive_class_name(filename)
        return {
            "package " .. pkg,
            "",
            "import org.junit.jupiter.api.Test",
            "import org.junit.jupiter.api.DisplayName",
            "",
            "class " .. class .. " {",
            "",
            "    @Test",
            '    @DisplayName("테스트코드명")',
            "    fun `테스트코드명`() {",
            "        // GIVEN",
            "        // WHEN",
            "        // THEN",
            "    }",
            "}",
            "",
        }
    end,
    go = function(filename)
        return {
            "package " .. go_package(filename),
            "",
            'import "testing"',
            "",
            "func Test테스트코드명(t *testing.T) {",
            '    t.Run("테스트코드명", func(t *testing.T) {',
            "        // GIVEN",
            "        // WHEN",
            "        // THEN",
            '        t.Fatal("Should be implemented")',
            "    })",
            "}",
            "",
        }
    end,
    py = function(_)
        return {
            "def test_테스트코드명() -> None:",
            '    """테스트코드명"""',
            "    # GIVEN",
            "    # WHEN",
            "    # THEN",
            '    raise NotImplementedError("Should be implemented")',
            "",
        }
    end,
    lua = function(filename)
        local name = lua_module_name(filename)
        return {
            'local H = require("tests.helpers")',
            "local assert_eq = H.assert_eq",
            "",
            "-- GIVEN",
            ('local %s = require("TODO")'):format(name),
            "",
            "-- WHEN",
            "local actual = nil",
            "",
            "-- THEN",
            'assert_eq(actual, nil, "테스트코드명")',
            "",
        }
    end,
}

local function lua_source_for_spec(filename)
    local spec = filename:match("/tests/(.+)_spec%.lua$")
    if not spec then
        return nil
    end

    local root = filename:match("^(.*)/tests/.+_spec%.lua$")
    local candidates = vim.fn.glob(root .. "/lua/**/" .. spec .. ".lua", false, true)
    vim.list_extend(candidates, vim.fn.glob(root .. "/lua/**/" .. spec:gsub("_", "-") .. ".lua", false, true))
    table.sort(candidates)
    return candidates[1]
end

local function alternate_target(filename)
    local target = filename:gsub("/lua/.*/([^/]+)%.lua$", function(name)
        return "/tests/" .. name:gsub("%-", "_") .. "_spec.lua"
    end)
    if target ~= filename then
        return target
    end

    target = lua_source_for_spec(filename)
    if target then
        return target
    end

    target = filename:gsub("/src/main/java/(.*)%.java$", "/src/test/java/%1Test.java")
    if target ~= filename then
        return target
    end

    target = filename:gsub("/src/test/java/(.*)Test%.java$", "/src/main/java/%1.java")
    if target ~= filename then
        return target
    end

    target = filename:gsub("/src/main/kotlin/(.*)%.kt$", "/src/test/kotlin/%1Test.kt")
    if target ~= filename then
        return target
    end

    target = filename:gsub("/src/test/kotlin/(.*)Test%.kt$", "/src/main/kotlin/%1.kt")
    if target ~= filename then
        return target
    end

    if filename:match("_test%.go$") then
        return filename:gsub("_test%.go$", ".go")
    end

    target = filename:gsub("%.go$", "_test.go")
    if target ~= filename then
        return target
    end

    target = filename:gsub("/tests/test_([^/]+)%.py$", "/%1.py")
    if target ~= filename then
        return target
    end

    target = filename:gsub("/([^/]+)%.py$", "/tests/test_%1.py")
    if target ~= filename then
        return target
    end

    return nil
end

function alternate_templates.write(filename)
    local ext = filename:match("%.([^.]+)$")
    local maker = templates[ext]
    if not maker then
        return
    end
    -- other.nvim 은 새 파일의 상위 디렉터리를 만들지 않으므로 직접 보장한다.
    vim.fn.mkdir(vim.fn.fnamemodify(filename, ":h"), "p")
    -- onOpenFile 은 :edit 보다 먼저 실행되므로 buffer 로드 이후로 지연한다.
    vim.schedule(function()
        local bufnr = vim.fn.bufnr(filename)
        if bufnr == -1 then
            return
        end
        if vim.api.nvim_buf_line_count(bufnr) > 1 then
            return -- 이미 내용이 있는 buffer 는 건드리지 않는다.
        end
        local first = vim.api.nvim_buf_get_lines(bufnr, 0, 1, false)[1]
        if first and first ~= "" then
            return
        end
        vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, maker(filename))
    end)
end

function alternate_templates.open(filename)
    local exists = vim.fn.filereadable(filename) == 1
    if not exists then
        alternate_templates.write(filename)
    end
    vim.cmd.edit(vim.fn.fnameescape(filename))
end

-- Rust project 는 unit test 를 대상 코드 옆에 두는 경우가 많으므로
-- alternate 는 inline `#[cfg(test)] mod tests` 로 이동한다.

local alternate_rust = {}

function alternate_rust.jump_to_test_block()
    local bufnr = vim.api.nvim_get_current_buf()
    local ok, parser = pcall(vim.treesitter.get_parser, bufnr, "rust")
    if not ok or not parser then
        vim.notify("rust treesitter parser not available", vim.log.levels.WARN)
        return
    end
    local tree = parser:parse()[1]
    if not tree then
        return
    end
    local query = vim.treesitter.query.parse(
        "rust",
        [[
        (mod_item
          name: (identifier) @name
          (#match? @name "^tests?$")
        ) @mod
        ]]
    )
    for id, node in query:iter_captures(tree:root(), bufnr) do
        if query.captures[id] == "mod" then
            local row, col = node:range()
            vim.api.nvim_win_set_cursor(0, { row + 1, col })
            return
        end
    end
    -- tests module 이 없으면 파일 끝에 skeleton 을 추가하고 내부로 이동한다.
    local line_count = vim.api.nvim_buf_line_count(bufnr)
    local skeleton = {
        "",
        "#[cfg(test)]",
        "mod tests {",
        "    use super::*;",
        "",
        "    #[test]",
        "    fn 테스트코드명() {",
        "        // GIVEN",
        "        // WHEN",
        "        // THEN",
        '        unimplemented!("Should be implemented");',
        "    }",
        "}",
    }
    vim.api.nvim_buf_set_lines(bufnr, line_count, line_count, false, skeleton)
    vim.api.nvim_win_set_cursor(0, { line_count + 3, 0 })
end

-- keymap 과 debugger 호출이 같은 JVM/Rust/Neotest 동작으로 수렴하도록
-- public entry point 는 얇게 유지한다.

function M.pick_java_tests()
    -- Java 전용 Gradle test picker 를 열어 class/method 단위 실행을 고른다.
    jvm_gradle.pick_java_tests()
end

function M.pick_jvm_tests()
    -- Java/Kotlin test picker 를 열어 JVM 계열 테스트를 같은 UI 로 고른다.
    jvm_gradle.pick_jvm_tests()
end

function M.stop()
    -- 실행 중인 Neotest/Gradle 작업을 사용자 명령에서 중단한다.
    jvm_gradle.stop()
end

function M.run_last()
    -- 현재 프로젝트의 마지막 실행을 같은 task 와 필터로 다시 실행한다.
    jvm_gradle.run_last()
end

function M.run_nearest_verbose()
    -- 커서 주변 JVM test 를 자세한 로그 옵션으로 실행한다.
    jvm_gradle.run_nearest_verbose()
end

function M.run_nearest()
    -- 커서 주변 JVM test 를 기본 옵션으로 실행한다.
    jvm_gradle.run_nearest()
end

function M.run_file()
    -- 현재 JVM test 파일 전체를 실행한다.
    jvm_gradle.run_file()
end

function M.watch_file()
    -- 현재 JVM test 파일을 watch mode 로 반복 실행한다.
    jvm_gradle.watch_file()
end

function M.debug_test()
    -- 현재 JVM test 를 Gradle/Neotest context 에 맞춰 DAP debug 로 실행한다.
    jvm_gradle.debug_test()
end

function M.jump_alternate()
    -- source/test alternate 이동을 Rust inline tests 와 일반 file pair 로 나눠 처리한다.
    if vim.bo.filetype == "rust" then
        alternate_rust.jump_to_test_block()
        return
    end

    local target = alternate_target(vim.fn.expand("%:p"))
    if target then
        alternate_templates.open(target)
        return
    end

    vim.cmd("Other")
end

function M.write_alternate_template(filename)
    -- other.nvim 이 새 test 파일을 만들 때 언어별 skeleton 을 채운다.
    alternate_templates.write(filename)
end

-- load policy, adapter, keymap-facing test API 가 하나의 세로 기능 묶음으로
-- 남도록 Neotest plugin spec 도 이 파일에 둔다.

M._test = {
    gradle = jvm_gradle._test,
    alternate_target = alternate_target,
}

_G.__test_alternate = M

return {
    -- neotest 를 Java/Kotlin/Go/Python/Rust 공통 test runner UI 로 사용한다.
    -- 언어별 adapter 와 keymap-facing helper 를 이 파일의 vertical slice 로 묶는다.
    {
        "nvim-neotest/neotest",
        dependencies = {
            "nvim-neotest/nvim-nio",
            "nvim-lua/plenary.nvim",
            "antoinemadec/FixCursorHold.nvim",
            "nvim-treesitter/nvim-treesitter",
            -- neotest-java update 는 아래 Path:append patch 와 tonys-nix 의
            -- JUnit JAR pin 을 함께 확인해야 한다.
            "rcasia/neotest-java",
            "fredrikaverpil/neotest-golang",
            "nvim-neotest/neotest-python",
            -- non-Rust buffer 가 먼저 열려도 Rust adapter 를 사용할 수 있도록
            -- neotest setup 전에 rustaceanvim 을 로드한다.
            "mrcjkb/rustaceanvim",
        },
        ft = { "java", "kotlin", "go", "python", "rust" },
        keys = function()
            return require("config.keymaps").bind("test")
        end,
        config = function()
            -- neotest-java v0.37.3 의 Path:append 는 `other` 를 string 으로
            -- 가정하지만 Gradle build dir resolution 은 다른 Path 를 넘길 수 있다.
            -- Spring test discovery 가 crash 나지 않도록 table arg 를 tostring 으로
            -- 강제 변환한다.
            --
            -- 2026-05-31 neotest-java HEAD 동작에 맞춘 patch 다.
            -- `:Lazy update neotest-java` 이후에는 다음을 실행한다.
            --   git -C ~/.local/share/nvim/lazy/neotest-java log --oneline \
            --       -- lua/neotest-java/model/path.lua \
            --       lua/neotest-java/build_tool/build_tool.lua
            -- 두 파일 중 하나라도 바뀌면 이 patch 를 끄고 Spring test 를 실행한다.
            -- upstream 이 Path table concatenation 을 처리하면 이 patch 를 삭제한다.
            do
                local ok, Path = pcall(require, "neotest-java.model.path")
                if ok and Path and Path.append then
                    local orig_append = Path.append
                    Path.append = function(self, other)
                        if type(other) == "table" then
                            other = tostring(other)
                        end
                        return orig_append(self, other)
                    end
                end
            end

            local adapters = {}
            local function add(name, factory)
                local ok, mod = pcall(require, name)
                if ok then
                    table.insert(adapters, factory and factory(mod) or mod)
                end
            end
            -- JAR version 은 Nix 로 pin 하고 tonys-nix 에서 review 하므로
            -- neotest-java 의 JUnit update popup 은 숨긴다.
            add("neotest-java", function(mod)
                return mod({ disable_update_notifications = true })
            end)
            add("neotest-golang", function(mod)
                return mod({})
            end)
            add("neotest-python", function(mod)
                return mod({ runner = "pytest" })
            end)
            -- rustaceanvim 의 neotest module 은 factory 가 아니라 adapter table 이다.
            add("rustaceanvim.neotest")

            require("neotest").setup({
                adapters = adapters,
                quickfix = { open = false },
                output = { open_on_run = false },
                output_panel = { open = "botright 18split" },
                summary = {
                    open = "botright 50vsplit",
                    follow = true,
                    expand_errors = true,
                    count = true,
                },
                consumers = {
                    open_output_panel = function(client)
                        client.listeners.run = function()
                            vim.schedule(function()
                                require("neotest").output_panel.open()
                            end)
                        end
                        return {}
                    end,
                },
                icons = {
                    passed = "✓",
                    failed = "✗",
                    running = "",
                    skipped = "",
                    unknown = "?",
                },
                discovery = { enabled = true },
                diagnostic = { enabled = true },
                status = { enabled = true, signs = true, virtual_text = false },
            })
        end,
    },
}
