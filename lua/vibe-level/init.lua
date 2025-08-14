local M = {}

-- Constants
local INDENT_SPACES = 4
local DEFAULT_TIMEOUT = 30000
local DEFAULT_TEMPERATURE = 0.3
local DEFAULT_TOP_P = 0.9

-- Default configuration
local config = {
  ollama_url = os.getenv("OLLAMA_URL") or "http://localhost:11434",
  model_name = os.getenv("OLLAMA_MODEL_VIBE_LEVEL") or "llama2",
  keybind = "<leader>zv",
  timeout = DEFAULT_TIMEOUT,
  context = "FUNC_LEVEL", -- "FUNC_LEVEL" or "FILE_LEVEL"
}

-- Safe HTTP client using vim.fn.system
local function http_request(url, data)
  local json = vim.fn.json_encode(data)

  -- Build curl command safely
  local cmd = {
    'curl',
    '-s',
    '-X', 'POST',
    url,
    '-H', 'Content-Type: application/json',
    '--max-time', tostring(math.floor(config.timeout / 1000)),
    '-d', json
  }

  -- Execute safely using vim.fn.system
  local result = vim.fn.system(cmd)
  local exit_code = vim.v.shell_error

  if exit_code ~= 0 then
    return nil, string.format("curl failed with exit code %d", exit_code)
  end

  if not result or result == "" then
    return nil, "Empty response from Ollama"
  end

  local ok, decoded = pcall(vim.fn.json_decode, result)
  if not ok then
    return nil, "Failed to decode JSON response: " .. tostring(result):sub(1, 100)
  end

  return decoded, nil
end

-- Send prompt to Ollama with validation
local function query_ollama(prompt)
  if not prompt or prompt == "" then
    return nil, "Empty prompt provided"
  end

  local url = config.ollama_url .. "/api/generate"
  local data = {
    model = config.model_name,
    prompt = prompt,
    stream = false,
    options = {
      temperature = DEFAULT_TEMPERATURE,
      top_p = DEFAULT_TOP_P,
    }
  }

  local response, err = http_request(url, data)
  if err then
    return nil, err
  end

  if not response then
    return nil, "Invalid response from Ollama"
  end

  if response.error then
    return nil, "Ollama error: " .. tostring(response.error)
  end

  if response.response then
    return response.response, nil
  else
    return nil, "No response field in model output"
  end
end

-- Get treesitter utilities (kept for potential future use)
-- local function get_ts_utils()
--   local ok, ts_utils = pcall(require, 'nvim-treesitter.ts_utils')
--   if not ok then
--     return nil, "nvim-treesitter not installed"
--   end
--   return ts_utils, nil
-- end

-- Get Python parser
local function get_python_parser(bufnr)
  local ok, parser = pcall(vim.treesitter.get_parser, bufnr, 'python')
  if not ok then
    return nil, "Python treesitter parser not available"
  end
  return parser, nil
end

-- Find function node at cursor using treesitter
local function find_function_at_cursor(bufnr, row)
  local parser, err = get_python_parser(bufnr)
  if not parser then
    return nil, err
  end

  local tree = parser:parse()[1]
  if not tree then
    return nil, "Failed to parse buffer"
  end

  local root = tree:root()

  -- Query to find function definitions
  local query = vim.treesitter.query.parse('python', [[
    (function_definition) @function
    (async_function_definition) @function
  ]])

  -- Find the function containing the cursor
  local function_node = nil
  for _, node in query:iter_captures(root, bufnr, 0, -1) do
    local start_row, _, end_row, _ = node:range()
    if start_row < row and row <= end_row then
      function_node = node
    end
  end

  if not function_node then
    return nil, "No function found at cursor position"
  end

  return function_node, nil
end

-- Extract function components using treesitter
local function parse_function_with_treesitter(function_node, bufnr)
  local result = {
    has_docstring = false,
    has_body = false,
    is_empty_body = false,
    signature = nil,
    docstring = nil,
    body = nil,
    function_node = function_node
  }

  -- Query for function components
  local query = vim.treesitter.query.parse('python', [[
    (function_definition
      name: (identifier) @name
      parameters: (parameters) @params
      body: (block
        . (expression_statement
            (string) @docstring)?
        . (_)* @body))

    (async_function_definition
      name: (identifier) @name
      parameters: (parameters) @params
      body: (block
        . (expression_statement
            (string) @docstring)?
        . (_)* @body))
  ]])

  local captures = {}
  for id, node, _ in query:iter_captures(function_node, bufnr) do
    local name = query.captures[id]
    captures[name] = node
  end

  -- Extract signature
  if captures.name and captures.params then
    local name_text = vim.treesitter.get_node_text(captures.name, bufnr)
    local params_text = vim.treesitter.get_node_text(captures.params, bufnr)
    result.signature = name_text .. params_text
  end

  -- Check for docstring
  if captures.docstring then
    result.has_docstring = true
    result.docstring = vim.treesitter.get_node_text(captures.docstring, bufnr)
  end

  -- Check body content
  if captures.body then
    result.has_body = true
    local body_text = vim.treesitter.get_node_text(captures.body, bufnr)
    result.body = body_text

    -- Check if body is just ellipsis or pass
    local trimmed = body_text:match("^%s*(.-)%s*$")
    if trimmed == "..." or trimmed == "pass" then
      result.is_empty_body = true
    end
  else
    -- Check for ellipsis/pass in function body
    local body_node = function_node:field("body")[1]
    if body_node then
      local body_text = vim.treesitter.get_node_text(body_node, bufnr)
      local trimmed = body_text:match("^%s*(.-)%s*$")
      if trimmed == "..." or trimmed == "pass" or trimmed:match("^%.%.%.$") then
        result.is_empty_body = true
      end
    end
  end

  return result
end

-- Check if parameters contain ellipsis
local function has_ellipsis_params(signature)
  return signature and signature:match("%.%.%.")
end

-- Generate completion based on parsed function
local function generate_completion_from_parsed(parsed, full_file_lines, func_start_row)
  local prompt = ""
  local case_type

  -- Determine case type
  if parsed.has_docstring and (parsed.is_empty_body or not parsed.has_body) then
    case_type = "docstring_only"
  elseif not parsed.has_docstring and parsed.has_body and not parsed.is_empty_body then
    case_type = "body_only"
  else
    return nil, "Cannot determine completion type"
  end

  if case_type == "docstring_only" then
    local signature = parsed.signature
    if not signature then
      return nil, "Failed to extract function signature"
    end

    if config.context == "FILE_LEVEL" then
      local file_context = table.concat(full_file_lines, "\n")
      prompt = string.format([[
You are a Python code generator. Here's the full file for context:

%s

Focus on the function starting at line %d. Given the function signature with ellipsis
parameters and docstring, complete the function by:
1. Using existing functions, classes, and imports from the file when appropriate
2. Replacing ellipsis (...) in parameters with proper parameter names and type annotations
3. Keeping any existing fixed parameters unchanged
4. Implementing the function body based on the docstring
5. Following the coding style and patterns used in the file

Function signature: %s
Docstring:
%s

Generate ONLY the complete function definition with proper parameters and body.
Do not include any explanations, markdown formatting, or code fences.
Output raw Python code only.]],
        file_context, func_start_row + 1, signature, parsed.docstring)
    else
      prompt = string.format([[
You are a Python code generator. Given a function signature with ellipsis parameters
and a docstring, complete the function by:
1. Replacing ellipsis (...) in parameters with proper parameter names and type annotations
2. Keeping any existing fixed parameters unchanged
3. Implementing the function body based on the docstring

Function signature: %s
Docstring:
%s

Generate ONLY the complete function definition with proper parameters and body.
Do not include any explanations, markdown formatting, or code fences.
Output raw Python code only.]],
        signature, parsed.docstring)
    end

  elseif case_type == "body_only" then
    -- Get full function text for context
    local func_text = vim.treesitter.get_node_text(parsed.function_node, 0)

    if config.context == "FILE_LEVEL" then
      local file_context = table.concat(full_file_lines, "\n")
      prompt = string.format([[
You are a Python documentation generator. Here's the full file for context:

%s

Focus on the function starting at line %d. Given the function implementation,
generate a comprehensive docstring that:
1. Describes what the function does in relation to other functions in the file
2. Documents all parameters with their types
3. Documents the return value and its type
4. Includes any relevant examples or usage notes
5. Follows the docstring style used in the file

Function:
%s

Generate ONLY the docstring in triple quotes format.
Do not include the function definition, explanations, or markdown formatting.
Output raw Python docstring only.]],
        file_context, func_start_row + 1, func_text)
    else
      prompt = string.format([[
You are a Python documentation generator. Given a function with its implementation,
generate a comprehensive docstring.

Function:
%s

Generate ONLY the docstring in triple quotes format. Include description, parameters,
return value, and any relevant examples. Do not include the function definition,
explanations, or markdown formatting. Output raw Python docstring only.]],
        func_text)
    end
  end

  return query_ollama(prompt)
end

-- Main function to handle vibe level completion
local function vibe_level_complete()
  local bufnr = vim.api.nvim_get_current_buf()
  local filetype = vim.bo[bufnr].filetype

  if filetype ~= "python" then
    vim.notify("Vibe level currently only supports Python files", vim.log.levels.WARN)
    return
  end

  -- Check for treesitter availability
  local has_ts = pcall(require, 'nvim-treesitter')
  if not has_ts then
    vim.notify("nvim-treesitter is required for vibe-level.nvim", vim.log.levels.ERROR)
    return
  end

  -- Get current cursor position
  local cursor = vim.api.nvim_win_get_cursor(0)
  local row = cursor[1] - 1  -- Convert to 0-indexed

  -- Find function at cursor using treesitter
  local function_node, err = find_function_at_cursor(bufnr, row)
  if not function_node then
    vim.notify("Error: " .. (err or "Unknown error"), vim.log.levels.WARN)
    return
  end

  -- Parse function with treesitter
  local parsed = parse_function_with_treesitter(function_node, bufnr)

  -- Check if we can process this function
  local can_process = false
  local case_type = nil

  if parsed.has_docstring and (parsed.is_empty_body or not parsed.has_body) then
    -- Has docstring but empty/no body
    case_type = "docstring_only"
    can_process = true
  elseif not parsed.has_docstring and parsed.has_body and not parsed.is_empty_body then
    -- Has body but no docstring
    case_type = "body_only"
    can_process = true
  end

  if not can_process then
    vim.notify("Function must have either docstring+empty body or body+no docstring", vim.log.levels.INFO)
    return
  end

  -- Show loading message
  vim.notify("Generating vibe level completion...", vim.log.levels.INFO)

  -- Get full file lines for context
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local func_start_row = function_node:range()

  -- Generate completion
  local completion, gen_err = generate_completion_from_parsed(parsed, lines, func_start_row)
  if gen_err then
    vim.notify("Error generating completion: " .. gen_err, vim.log.levels.ERROR)
    return
  end

  if not completion then
    vim.notify("No completion generated", vim.log.levels.WARN)
    return
  end

  -- Apply completion based on case type
  local start_row, _, end_row, _ = function_node:range()

  if case_type == "docstring_only" then
    -- Replace entire function
    local new_lines = vim.split(completion, "\n")
    vim.api.nvim_buf_set_lines(bufnr, start_row, end_row + 1, false, new_lines)
  elseif case_type == "body_only" then
    -- Insert docstring after function definition
    local docstring_lines = vim.split(completion, "\n")

    -- Get function definition line
    local def_line_node = function_node:child(0)  -- First child is usually the def line
    if def_line_node then
      -- local def_end_row = def_line_node:end_()  -- Not currently used

      -- Add proper indentation
      local func_text = vim.api.nvim_buf_get_lines(bufnr, start_row, start_row + 1, false)[1]
      local indent = func_text:match("^(%s*)") or ""
      local body_indent = indent .. string.rep(" ", INDENT_SPACES)

      for i, line in ipairs(docstring_lines) do
        docstring_lines[i] = body_indent .. line
      end

      -- Insert after the function definition line
      vim.api.nvim_buf_set_lines(bufnr, start_row + 1, start_row + 1, false, docstring_lines)
    end
  end

  vim.notify("Vibe level completion applied!", vim.log.levels.INFO)
end

-- Setup function with validation
function M.setup(opts)
  -- Validate and merge config
  if opts then
    if opts.timeout and type(opts.timeout) == "number" then
      opts.timeout = math.max(1000, math.min(120000, opts.timeout))
    end

    if opts.context and opts.context ~= "FUNC_LEVEL" and opts.context ~= "FILE_LEVEL" then
      vim.notify("Invalid context value. Using default FUNC_LEVEL", vim.log.levels.WARN)
      opts.context = "FUNC_LEVEL"
    end
  end

  config = vim.tbl_deep_extend("force", config, opts or {})

  -- Check for treesitter
  local has_ts = pcall(require, 'nvim-treesitter')
  if not has_ts then
    vim.notify("Warning: nvim-treesitter is required for vibe-level.nvim", vim.log.levels.WARN)
  end

  -- Create user command
  vim.api.nvim_create_user_command("VibeLevel", vibe_level_complete, {
    desc = "Complete function at vibe level"
  })

  -- Set up keybinding if provided
  if config.keybind and config.keybind ~= "" then
    vim.keymap.set("n", config.keybind, vibe_level_complete, {
      desc = "Vibe Level Complete",
      silent = true
    })
  end
end

-- Export for testing
M._internals = {
  find_function_at_cursor = find_function_at_cursor,
  parse_function_with_treesitter = parse_function_with_treesitter,
  has_ellipsis_params = has_ellipsis_params
}

return M