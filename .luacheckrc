globals = {
    "vim"
}

max_line_length = 120
ignore = {
    "212",  -- Unused argument
    "631",  -- Line too long (will fix manually for important lines)
}

files["test/"] = {
    ignore = {
        "113",  -- Accessing undefined global (for test-specific globals)
    }
}