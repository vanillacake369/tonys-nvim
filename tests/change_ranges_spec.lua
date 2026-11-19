local H = require("tests.helpers")
local ranges = require("config.change_ranges")

local function run_git(root, args)
    local result = vim.system(vim.list_extend({ "git" }, args), { cwd = root, text = true }):wait()
    assert(result.code == 0, result.stderr)
    return result.stdout
end

local root = H.temp_root()
run_git(root, { "init", "-q" })
run_git(root, { "config", "user.email", "test@example.invalid" })
run_git(root, { "config", "user.name", "Test" })
local path = H.write(root .. "/src/sample.go", { "a", "b", "c", "d", "e" })
run_git(root, { "add", "src/sample.go" })
run_git(root, { "commit", "-qm", "baseline" })

H.write(path, { "A", "b", "c", "d", "E" })
run_git(root, { "add", "src/sample.go" })
H.write(path, { "A", "b", "C", "d", "E" })
local bufnr = vim.api.nvim_create_buf(true, false)
vim.api.nvim_buf_set_name(bufnr, path)
vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "A", "b", "C*", "d", "E" })
H.assert_eq(
    ranges.get(bufnr),
    { { start_line = 0, end_line = 0 }, { start_line = 2, end_line = 2 }, { start_line = 4, end_line = 4 } },
    "staged, unstaged, and unsaved edits should be unioned"
)

local shifted_path = H.write(root .. "/src/shifted.go", { "one", "two", "three", "four" })
run_git(root, { "add", "src/shifted.go" })
run_git(root, { "commit", "-qm", "add shifted baseline" })
H.write(shifted_path, { "one", "two", "three", "FOUR" })
local shifted_buf = vim.api.nvim_create_buf(true, false)
vim.api.nvim_buf_set_name(shifted_buf, shifted_path)
vim.api.nvim_buf_set_lines(shifted_buf, 0, -1, false, { "inserted", "one", "two", "three", "FOUR" })
H.assert_eq(
    ranges.get(shifted_buf),
    { { start_line = 0, end_line = 0 }, { start_line = 4, end_line = 4 } },
    "unsaved insertions above disk changes must shift Git hunk coordinates"
)

local eof_path = H.write(root .. "/src/eof.go", { "one", "two" })
run_git(root, { "add", "src/eof.go" })
run_git(root, { "commit", "-qm", "add eof baseline" })
local eof_buf = vim.api.nvim_create_buf(true, false)
vim.api.nvim_buf_set_name(eof_buf, eof_path)
vim.api.nvim_buf_set_lines(eof_buf, 0, -1, false, { "one", "two", "three" })
H.assert_eq(
    ranges.get(eof_buf),
    { { start_line = 2, end_line = 2 } },
    "an unsaved line appended at EOF must not include the prior line"
)

local special_path = H.write(root .. "/src/keymaps.lua", { "one", "two", "three" })
run_git(root, { "add", "src/keymaps.lua" })
run_git(root, { "commit", "-qm", "add special-path baseline" })
H.write(special_path, { "one", "TWO", "three" })
local special_buf = vim.api.nvim_create_buf(true, false)
vim.api.nvim_buf_set_name(special_buf, root .. "/src/k[e]ymaps.lua")
vim.api.nvim_buf_set_lines(special_buf, 0, -1, false, { "one", "TWO", "three" })
H.assert_eq(
    ranges.get(special_buf),
    { { start_line = 0, end_line = 2 } },
    "a metacharacter filename must not resolve to a different tracked file"
)

local rename_path = root .. "/src/renamed.go"
H.write(shifted_path, { "one", "two", "three", "four" })
run_git(root, { "mv", "src/shifted.go", "src/renamed.go" })
local rename_buf = vim.api.nvim_create_buf(true, false)
vim.api.nvim_buf_set_name(rename_buf, rename_path)
vim.api.nvim_buf_set_lines(rename_buf, 0, -1, false, { "one", "two", "three", "four" })
H.assert_eq(ranges.get(rename_buf), {}, "a pure staged rename should not mark every line as changed")

local untracked = H.write(root .. "/new file.go", { "first", "second" })
local untracked_buf = vim.api.nvim_create_buf(true, false)
vim.api.nvim_buf_set_name(untracked_buf, untracked)
vim.api.nvim_buf_set_lines(untracked_buf, 0, -1, false, { "first", "second" })
H.assert_eq(
    ranges.get(untracked_buf),
    { { start_line = 0, end_line = 1 } },
    "untracked files should treat the full buffer as changed"
)

local deletion_root = H.temp_root()
run_git(deletion_root, { "init", "-q" })
run_git(deletion_root, { "config", "user.email", "test@example.invalid" })
run_git(deletion_root, { "config", "user.name", "Test" })
local deletion_path = H.write(deletion_root .. "/delete.go", { "keep", "remove", "also-keep" })
run_git(deletion_root, { "add", "delete.go" })
run_git(deletion_root, { "commit", "-qm", "baseline" })
H.write(deletion_path, { "keep", "also-keep" })
local deletion_buf = vim.api.nvim_create_buf(true, false)
vim.api.nvim_buf_set_name(deletion_buf, deletion_path)
vim.api.nvim_buf_set_lines(deletion_buf, 0, -1, false, { "keep", "also-keep" })
H.assert_eq(
    ranges.get(deletion_buf),
    { { start_line = 0, end_line = 0 } },
    "a deleted line should anchor to the closest remaining line"
)

vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "A*", "b*", "C", "d", "E*" })
H.assert_eq(
    ranges.get(bufnr),
    { { start_line = 0, end_line = 2 }, { start_line = 4, end_line = 4 } },
    "overlapping and adjacent change ranges should be merged"
)

local dollar_path = H.write(root .. "/src/$HOME.go", { "one", "two" })
run_git(root, { "add", "--", "src/$HOME.go" })
run_git(root, { "commit", "-qm", "add literal dollar path" })
H.write(dollar_path, { "one", "TWO" })
local dollar_buf = vim.api.nvim_create_buf(true, false)
vim.api.nvim_buf_set_name(dollar_buf, dollar_path)
vim.api.nvim_buf_set_lines(dollar_buf, 0, -1, false, { "one", "TWO" })
H.assert_eq(
    ranges.get(dollar_buf),
    { { start_line = 1, end_line = 1 } },
    "environment-like filename text must not be expanded"
)

local empty_path = H.write(root .. "/src/empty.go", {})
run_git(root, { "add", "src/empty.go" })
run_git(root, { "commit", "-qm", "add empty file" })
local empty_buf = vim.api.nvim_create_buf(true, false)
vim.api.nvim_buf_set_name(empty_buf, empty_path)
vim.api.nvim_buf_set_lines(empty_buf, 0, -1, false, { "" })
H.assert_eq(ranges.get(empty_buf), {}, "an unchanged zero-byte file should have no changed lines")

local bom_path = root .. "/src/bom.go"
vim.fn.writefile({ "\239\187\191one", "two" }, bom_path)
run_git(root, { "add", "src/bom.go" })
run_git(root, { "commit", "-qm", "add utf8 bom file" })
local bom_buf = vim.api.nvim_create_buf(true, false)
vim.api.nvim_buf_set_name(bom_buf, bom_path)
vim.api.nvim_buf_set_lines(bom_buf, 0, -1, false, { "one", "two" })
H.assert_eq(ranges.get(bom_buf), {}, "a clean UTF-8 BOM file should compare in Neovim's buffer representation")

vim.bo[dollar_buf].fileencoding = "utf-16le"
local encoding_ranges, encoding_error = ranges.get(dollar_buf)
H.assert_eq(encoding_ranges, nil, "unsupported buffer encodings should fail closed")
assert(encoding_error and encoding_error ~= "", "unsupported encoding should explain why range calculation stopped")

local unborn_root = assert(vim.uv.fs_realpath(H.temp_root()))
local unborn_path = H.write(unborn_root .. "/new.go", { "one", "two" })
local unborn_buf = vim.api.nvim_create_buf(true, false)
vim.api.nvim_buf_set_name(unborn_buf, unborn_path)
vim.api.nvim_buf_set_lines(unborn_buf, 0, -1, false, { "one", "two" })
local unborn_git = vim.system({ "git", "init", "-q" }, { cwd = unborn_root }):wait()
assert(unborn_git.code == 0, "git init should create an unborn test repository")
local unborn_add = vim.system({ "git", "-C", unborn_root, "add", "new.go" }):wait()
assert(unborn_add.code == 0, "git add should stage the new file")
H.assert_eq(
    ranges.get(unborn_buf),
    { { start_line = 0, end_line = 1 } },
    "a confirmed unborn repository should treat its staged file as new"
)

H.write(root .. "/src/large.go", { "a", "b", "c", "d" })
run_git(root, { "add", "src/large.go" })
run_git(root, { "commit", "-qm", "add rename baseline" })
run_git(root, { "mv", "src/large.go", "src/large-renamed.go" })
local large_target = root .. "/src/large-renamed.go"
H.write(large_target, { "A", "B", "C", "d" })
local large_buf = vim.api.nvim_create_buf(true, false)
vim.api.nvim_buf_set_name(large_buf, large_target)
vim.api.nvim_buf_set_lines(large_buf, 0, -1, false, { "A", "B", "C", "d" })
H.assert_eq(
    ranges.get(large_buf),
    { { start_line = 0, end_line = 2 } },
    "staged rename metadata should preserve the source blob after large worktree edits"
)

local symlink_target = H.write(root .. "/src/symlink-target.go", { "one", "two" })
local symlink_path = root .. "/src/symlink.go"
assert(vim.uv.fs_symlink(symlink_target, symlink_path))
run_git(root, { "add", "src/symlink-target.go", "src/symlink.go" })
run_git(root, { "commit", "-qm", "add symlink" })
local symlink_buf = vim.api.nvim_create_buf(true, false)
vim.api.nvim_buf_set_name(symlink_buf, symlink_path)
vim.api.nvim_buf_set_lines(symlink_buf, 0, -1, false, { "one", "two" })
local symlink_ranges, symlink_error = ranges.get(symlink_buf)
H.assert_eq(symlink_ranges, nil, "tracked symlinks should fail closed instead of comparing link target text")
assert(
    symlink_error and symlink_error:find("symlinks", 1, true),
    "symlink refusal should explain the unsupported entry type"
)
vim.api.nvim_buf_delete(symlink_buf, { force = true })
local untracked_symlink_path = root .. "/src/untracked-link.go"
assert(vim.uv.fs_symlink(symlink_target, untracked_symlink_path))
local untracked_symlink_buf = vim.api.nvim_create_buf(true, false)
vim.api.nvim_buf_set_name(untracked_symlink_buf, untracked_symlink_path)
vim.api.nvim_buf_set_lines(untracked_symlink_buf, 0, -1, false, { "one", "two" })
local untracked_link_ranges, untracked_link_error = ranges.get(untracked_symlink_buf)
H.assert_eq(untracked_link_ranges, nil, "untracked symlinks should not receive the full-buffer range fallback")
assert(
    untracked_link_error and untracked_link_error:find("symlinks", 1, true),
    "untracked symlink refusal should explain the unsupported path"
)
vim.api.nvim_buf_delete(untracked_symlink_buf, { force = true })

local replaced_link_path = H.write(root .. "/src/replaced-link.go", { "one", "two" })
run_git(root, { "add", "src/replaced-link.go" })
run_git(root, { "commit", "-qm", "add regular file for symlink replacement" })
assert(vim.uv.fs_unlink(replaced_link_path))
assert(vim.uv.fs_symlink(symlink_target, replaced_link_path))
local replaced_link_buf = vim.api.nvim_create_buf(true, false)
vim.api.nvim_buf_set_name(replaced_link_buf, replaced_link_path)
vim.api.nvim_buf_set_lines(replaced_link_buf, 0, -1, false, { "one", "two" })
local replaced_link_ranges, replaced_link_error = ranges.get(replaced_link_buf)
H.assert_eq(replaced_link_ranges, nil, "worktree symlinks should be refused even when the index stores a regular file")
assert(
    replaced_link_error and replaced_link_error:find("symlinks", 1, true),
    "worktree symlink refusal should explain the unsupported path"
)

local outside = H.temp_root() .. "/plain.go"
local outside_buf = vim.api.nvim_create_buf(true, false)
vim.api.nvim_buf_set_name(outside_buf, outside)
vim.api.nvim_buf_set_lines(outside_buf, 0, -1, false, { "x" })
local result, err = ranges.get(outside_buf)
H.assert_eq(result, nil, "Git range errors should not return a broad fallback")
assert(err and err ~= "", "Git range errors should be explained")
local original_path = vim.env.PATH
vim.env.PATH = "/nonexistent"
local spawn_ok, missing_git_ranges, missing_git_error = pcall(ranges.get, bufnr)
vim.env.PATH = original_path
H.assert_eq(spawn_ok, true, "a missing Git executable should follow the nil/error result contract")
H.assert_eq(missing_git_ranges, nil, "a missing Git executable should not return a broad fallback")
assert(missing_git_error and missing_git_error ~= "", "missing Git should produce a useful error")

vim.api.nvim_buf_delete(bufnr, { force = true })
vim.api.nvim_buf_delete(untracked_buf, { force = true })
vim.api.nvim_buf_delete(shifted_buf, { force = true })
vim.api.nvim_buf_delete(eof_buf, { force = true })
vim.api.nvim_buf_delete(special_buf, { force = true })
vim.api.nvim_buf_delete(rename_buf, { force = true })
vim.api.nvim_buf_delete(dollar_buf, { force = true })
vim.api.nvim_buf_delete(empty_buf, { force = true })
vim.api.nvim_buf_delete(unborn_buf, { force = true })
vim.api.nvim_buf_delete(large_buf, { force = true })
vim.api.nvim_buf_delete(replaced_link_buf, { force = true })
vim.api.nvim_buf_delete(bom_buf, { force = true })
vim.api.nvim_buf_delete(deletion_buf, { force = true })
vim.api.nvim_buf_delete(outside_buf, { force = true })
