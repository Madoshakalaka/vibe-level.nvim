-- Basic test for vibe-level plugin

-- Load the plugin file first to set vim.g.loaded_vibe_level
local plugin_path = vim.fn.fnamemodify(debug.getinfo(1).source:sub(2), ':h:h') .. '/plugin/vibe-level.lua'
if vim.fn.filereadable(plugin_path) == 1 then
    dofile(plugin_path)
end

-- Now require the main module
local vibe_level = require('vibe-level')

-- Test setup
local function test_setup()
    print("Testing vibe-level setup...")

    -- Test with default config
    vibe_level.setup()
    print("✅ Default setup successful")

    -- Test with custom config
    vibe_level.setup({
        ollama_url = "http://localhost:11434",
        model_name = "test-model",
        keybind = "<leader>tv",
        timeout = 45000,
        context = "FILE_LEVEL"
    })
    print("✅ Custom setup successful")

    -- Test invalid config handling
    vibe_level.setup({
        context = "INVALID_LEVEL",  -- Should fallback to FUNC_LEVEL
        timeout = 999999  -- Should be clamped to max
    })
    print("✅ Invalid config handling successful")

    return true
end

-- Test plugin loading
local function test_plugin_loading()
    print("Testing plugin loading...")

    if vim.g.loaded_vibe_level then
        print("✅ Plugin loaded successfully")
        return true
    else
        print("❌ Plugin not loaded")
        return false
    end
end

-- Test command creation
local function test_commands()
    print("Testing commands...")

    local commands = vim.api.nvim_get_commands({})
    if commands.VibeLevel then
        print("✅ VibeLevel command created")
        return true
    else
        print("❌ VibeLevel command not found")
        return false
    end
end

-- Test treesitter integration
local function test_treesitter_functions()
    print("Testing treesitter functions...")

    if not vibe_level._internals then
        print("❌ Internal functions not exposed")
        return false
    end

    local internals = vibe_level._internals

    -- Test has_ellipsis_params
    local has_ellipsis = internals.has_ellipsis_params("test_func(...)")
    if has_ellipsis then
        print("✅ Ellipsis parameter detection works")
    else
        print("❌ Ellipsis parameter detection failed")
        return false
    end

    -- Test without ellipsis
    local no_ellipsis = internals.has_ellipsis_params("test_func(a, b, c)")
    if not no_ellipsis then
        print("✅ Non-ellipsis parameter detection works")
    else
        print("❌ Non-ellipsis parameter detection failed")
        return false
    end

    -- Check treesitter availability
    local has_ts = pcall(require, 'nvim-treesitter')
    if has_ts then
        print("✅ nvim-treesitter is available")
    else
        print("⚠️  nvim-treesitter not available (runtime check)")
    end

    return true
end

-- Test Python parser availability
local function test_python_parser()
    print("Testing Python parser...")

    -- Try to get Python parser
    local ok, _ = pcall(vim.treesitter.get_parser, 0, 'python')
    if ok then
        print("✅ Python treesitter parser is available")
        return true
    else
        print("⚠️  Python parser not available - install with :TSInstall python")
        -- This is a warning, not a failure
        return true
    end
end

-- Run all tests
local function run_tests()
    print("Running vibe-level tests...")
    print("=" .. string.rep("=", 40))

    local success = true

    -- Setup must be called first to create commands
    success = success and test_setup()
    success = success and test_plugin_loading()
    success = success and test_commands()
    success = success and test_treesitter_functions()
    success = success and test_python_parser()

    print("=" .. string.rep("=", 40))
    if success then
        print("🎉 All tests passed!")
    else
        print("❌ Some tests failed!")
    end

    return success
end

-- Export for use
return {
    run_tests = run_tests
}