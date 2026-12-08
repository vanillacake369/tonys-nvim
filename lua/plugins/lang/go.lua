return {
    -- Go LSP(gopls)를 공통 lspconfig 서버 목록에 등록한다.
    -- placeholder, unimported completion, staticcheck 로 IDE 피드백을 강화한다.
    {
        "neovim/nvim-lspconfig",
        opts = function(_, opts)
            opts.servers = opts.servers or {}
            opts.servers.gopls = {
                cmd = { "gopls" },
                filetypes = { "go", "gomod", "gowork", "gotmpl" },
                settings = {
                    gopls = {
                        usePlaceholders = true,
                        completeUnimported = true,
                        staticcheck = true,
                        -- <leader>uh 에서 필요한 버퍼의 힌트를 켤 수 있다.
                        hints = {
                            assignVariableTypes = true,
                            parameterNames = true,
                            rangeVariableTypes = true,
                        },
                    },
                },
            }
        end,
    },
    -- Go 문법 파서를 treesitter 공통 ensure_installed 에 추가한다.
    -- go.mod/work/sum 까지 포함해 모듈 파일 편집도 같은 highlighting 을 쓴다.
    {
        "nvim-treesitter/nvim-treesitter",
        opts = function(_, opts)
            opts.ensure_installed = opts.ensure_installed or {}
            vim.list_extend(opts.ensure_installed, { "go", "gomod", "gowork", "gosum" })
        end,
    },
    -- Go lint 는 golangci-lint 로 모아 nvim-lint 실행 흐름에 태운다.
    {
        "mfussenegger/nvim-lint",
        opts = function(_, opts)
            opts.linters_by_ft = opts.linters_by_ft or {}
            opts.linters_by_ft.go = { "golangcilint" }
        end,
    },
    -- goimports가 Go 소스 포맷과 import 정리를 수행한다.
    -- go.mod/go.work는 goimports의 입력 포맷이 아니므로 연결하지 않는다.
    -- gotmpl은 템플릿 엔진별 포맷터를 별도로 결정한다.
    {
        "stevearc/conform.nvim",
        opts = function(_, opts)
            opts.formatters_by_ft = opts.formatters_by_ft or {}
            opts.formatters_by_ft.go = { "goimports" }
        end,
    },
    -- Delve DAP adapter 와 기본 launch/test configuration 을 등록한다.
    -- 공통 debugger keymap 이 Go buffer 에서 바로 동작하도록 하기 위한 설정이다.
    {
        "mfussenegger/nvim-dap",
        opts = function(_, opts)
            opts.setup = opts.setup or {}
            table.insert(opts.setup, function(dap)
                -- dlv 는 자기 cwd 에서 대상을 빌드한다. Neovim 의 cwd 가 모듈 밖이거나 다른
                -- 프로젝트면 빌드가 실패하므로 대상 패키지 디렉터리에서 adapter 를 띄운다.
                dap.adapters.delve = function(callback, config)
                    local program = config.program
                    local cwd = nil
                    if type(program) == "string" and program ~= "" then
                        cwd = vim.fn.isdirectory(program) == 1 and program or vim.fs.dirname(program)
                    end
                    callback({
                        type = "server",
                        port = "${port}",
                        executable = {
                            command = "dlv",
                            args = { "dap", "-l", "127.0.0.1:${port}" },
                            cwd = cwd,
                        },
                    })
                end
                -- ${file} 은 파일 하나만 빌드해서 같은 패키지의 다른 파일을 놓친다.
                -- 패키지 디렉터리를 넘겨 여러 파일로 된 패키지의 launch 와 test 를 디버그한다.
                dap.configurations.go = {
                    {
                        type = "delve",
                        name = "Debug (package)",
                        request = "launch",
                        program = "${fileDirname}",
                    },
                    {
                        type = "delve",
                        name = "Debug (package tests)",
                        request = "launch",
                        mode = "test",
                        program = "${fileDirname}",
                    },
                }
            end)
        end,
    },
}
