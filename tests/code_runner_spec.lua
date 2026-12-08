local H = require("tests.helpers")
local spec = require("plugins.core.code-runner")

-- GIVEN: 두 프로젝트와 실행 요청·template 등록을 기록하는 Overseer.
local base = vim.uv.fs_realpath(H.temp_root())
local original_buf = vim.api.nvim_get_current_buf()
local requests = {}
local templates = {}
local original_overseer = package.loaded.overseer
package.loaded.overseer = {
    setup = function() end,
    register_template = function(definition)
        table.insert(templates, definition)
    end,
    run_task = function(opts)
        table.insert(requests, opts)
    end,
}
spec.config(nil, spec.opts)

local function open(relative, lines, filetype)
    local path = H.write(base .. "/" .. relative, lines)
    vim.cmd("edit " .. vim.fn.fnameescape(path))
    vim.bo.filetype = filetype
    return path
end

local function template(name)
    for _, candidate in ipairs(templates) do
        if candidate.name == name then
            return candidate
        end
    end
    error("missing template " .. name)
end

local declared = {}
for _, item in ipairs(require("config.keymaps").definitions.runner) do
    declared[item[1]] = item
end

-- template 은 현재 버퍼의 프로젝트에서 실행한다.
H.write(base .. "/shop a/settings.gradle", { "" })
H.write(base .. "/shop-b/settings.gradle", { "" })
open("shop a/src/main/java/A.java", { "class A {}" }, "java")
H.assert_eq(template("Gradle: Build").builder({}).cwd, base .. "/shop a", "Build runs in the current project")
open("shop-b/src/main/java/B.java", { "class B {}" }, "java")
H.assert_eq(template("Gradle: Build").builder({}).cwd, base .. "/shop-b", "Build follows the current buffer")

-- Build 는 BUILD 태그 후보를 Overseer 에 넘기고, 여럿이면 Overseer 가 고르게 한다.
declared["<leader>rb"][2]()
H.assert_eq(requests[1], { tags = { "BUILD" }, first = false }, "<leader>rb should ask Overseer for BUILD tasks")
H.assert_eq(declared["<leader>rr"][2], "<cmd>OverseerRun<cr>", "<leader>rr should open the Overseer task list")

-- Go: 패키지 단위 작업은 현재 파일의 패키지 디렉터리에서, 모듈 테스트는 go.mod 에서 실행한다.
H.write(base .. "/svc/go.mod", { "module example.com/svc" })
open("svc/internal/cart/cart_test.go", { "package cart" }, "go")
local package_dir = base .. "/svc/internal/cart"
H.assert_eq(template("Go: Test").builder({}).cwd, base .. "/svc", "Go: Test should run in the module root")
for name, argv in pairs({
    ["Go: Test (Package)"] = { "go", "test", "-v", "." },
    ["Go: Race (Package)"] = { "go", "test", "-race", "." },
    ["Go: Benchmark (Package)"] = { "go", "test", "-run", "^$", "-bench", ".", "-benchmem", "." },
}) do
    local built = template(name).builder({})
    H.assert_eq(built.cmd, argv, name .. " argv")
    H.assert_eq(built.cwd, package_dir, name .. " cwd")
end
H.assert_eq(template("Go: Build").tags, { "BUILD" }, "Go should have a build candidate")
H.assert_eq(template("Go: Build").builder({}).cwd, base .. "/svc", "Go: Build runs in the module root")
local profile = template("Go: CPU Profile (Package)").builder({})
H.assert_eq(profile.cwd, package_dir, "Go profile cwd")
H.assert_eq(
    table.concat(profile.cmd, " "):find("-cpuprofile", 1, true) ~= nil,
    true,
    "Go profile should write a CPU profile"
)

-- 인프라 도구는 Overseer template 으로만 둔다. 결과는 task 출력과 quickfix 에서 본다.
H.write(base .. "/charts/web/Chart.yaml", { "name: web" })
open("charts/web/templates/deploy.yaml", { "kind: Deployment" }, "helm")
local chart = base .. "/charts/web"
local helm = template("Helm: Template").builder({})
H.assert_eq(helm.cmd, { "helm", "template", "web", chart }, "Helm: Template argv")
H.assert_eq(helm.cwd, chart, "Helm: Template cwd")
H.assert_eq(template("Helm: Template").condition.filetype, { "helm", "helm-values" }, "Helm filetypes")
-- 렌더하지 않은 템플릿은 YAML 이 아니므로 Kubeconform 후보에 넣지 않는다.
H.assert_eq(template("Kubeconform").condition.filetype, { "yaml" }, "Kubeconform filetypes")

H.write(base .. "/deploy/base/kustomization.yaml", { "resources: []" })
local manifest = open("deploy/base/svc.yaml", { "kind: Service" }, "yaml")
H.assert_eq(
    template("Kubeconform").builder({}).cmd,
    { "kubeconform", "-summary", "-ignore-missing-schemas", manifest },
    "Kubeconform argv"
)
local kustomize = template("Kustomize: Build").builder({})
H.assert_eq(kustomize.cmd, { "kustomize", "build", base .. "/deploy/base" }, "Kustomize: Build argv")
H.assert_eq(pcall(template("Actionlint").builder, {}), false, "Actionlint only applies to workflow files")

local workflow = open(".github/workflows/ci.yml", { "on: push" }, "yaml")
local actionlint = template("Actionlint").builder({})
H.assert_eq(actionlint.cmd, { "actionlint", workflow }, "Actionlint argv")
H.assert_eq(actionlint.cwd, base, "Actionlint runs from the repository root")
H.assert_eq(pcall(template("Kustomize: Build").builder, {}), false, "Kustomize needs a kustomization file")

local compose_file = open("app/compose.yaml", { "services: {}" }, "yaml.docker-compose")
local compose = template("Compose: Config").builder({})
H.assert_eq(compose.cmd, { "docker", "compose", "-f", compose_file, "config", "--quiet" }, "Compose: Config argv")
H.assert_eq(template("Compose: Config").condition.filetype, { "docker-compose" }, "Compose filetype")

-- Terraform Test 는 명시적 작업이고 현재 module 에서 실행한다.
open("infra/main.tf", { "" }, "terraform")
local terraform_test = template("Terraform: Test").builder({})
H.assert_eq(terraform_test.cmd, { "terraform", "test" }, "Terraform: Test argv")
H.assert_eq(terraform_test.cwd, base .. "/infra", "Terraform: Test cwd")
-- 기본 배치인 tests/*.tftest.hcl 에서도 module root 에서 실행한다.
open("infra/tests/main.tftest.hcl", { "" }, "hcl")
H.assert_eq(template("Terraform: Test").builder({}).cwd, base .. "/infra", "Terraform: Test runs in the module root")
open("infra/main.tf", { "" }, "terraform")
local terraform_validate = template("Terraform: Validate").builder({})
H.assert_eq(terraform_validate.cmd, { "terraform", "validate" }, "Terraform: Validate argv")
H.assert_eq(terraform_validate.cwd, base .. "/infra", "Terraform: Validate cwd")

-- pin 된 Overseer 에 없는 명령과 죽은 바인딩은 남기지 않는다.
local removed = { OverseerBuild = true, OverseerQuickAction = true, OverseerRestartLast = true }
for _, command in ipairs(spec.cmd) do
    H.assert_eq(removed[command], nil, command .. " is not provided by the pinned Overseer")
end
for _, item in pairs(declared) do
    if type(item[2]) == "string" then
        H.assert_eq(
            item[2]:find("OverseerBuild", 1, true)
                or item[2]:find("OverseerQuickAction", 1, true)
                or item[2]:find("OverseerRestartLast", 1, true),
            nil,
            item[1] .. " must not call a removed Overseer command"
        )
    end
end
H.assert_eq(declared["<leader>rq"], nil, "Quick Action binding should be removed")
H.assert_eq(declared["<leader>rl"], nil, "Restart Last binding should be removed")
H.assert_eq(declared["<leader>rp"], nil, "render has no dedicated binding; it is a task in <leader>rr")
H.assert_eq(declared["<leader>rv"], nil, "validate has no dedicated binding; it is a task in <leader>rr")
H.assert_eq(declared["<leader>rb"].desc, "Build (choose task)", "<leader>rb should describe the choice")
H.assert_eq(declared["<leader>ra"].desc, "Task Actions (restart, stop, open)", "<leader>ra should describe restart")

package.loaded.overseer = original_overseer
vim.api.nvim_del_augroup_by_name("OverseerOutputCloseKeymaps")
vim.api.nvim_set_current_buf(original_buf)
for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    if bufnr ~= original_buf and vim.api.nvim_buf_get_name(bufnr):find(base, 1, true) then
        vim.api.nvim_buf_delete(bufnr, { force = true })
    end
end
vim.fn.delete(base, "rf")
