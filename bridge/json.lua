-- Lightweight RFC 8259 JSON encoder/decoder for Balatro AI Bridge (LuaJIT / Lua 5.1)
local json = {}

local ARRAY_MT = { __json_array = true }

function json.array(t)
    return setmetatable(t or {}, ARRAY_MT)
end

local escape_char_map = {
    ["\\"] = "\\\\",
    ["\""] = "\\\"",
    ["\b"] = "\\b",
    ["\f"] = "\\f",
    ["\n"] = "\\n",
    ["\r"] = "\\r",
    ["\t"] = "\\t",
}

local function escape_char(c)
    return escape_char_map[c] or string.format("\\u%04x", c:byte())
end

local function encode_string(s)
    return '"' .. s:gsub('[%z\1-\31\\"]', escape_char) .. '"'
end

local function is_array(t)
    local mt = getmetatable(t)
    if mt == ARRAY_MT or (type(mt) == "table" and mt.__json_array) then
        return true
    end
    local count = 0
    local max_idx = 0
    for k, _ in pairs(t) do
        if type(k) ~= "number" or k <= 0 or math.floor(k) ~= k then
            return false
        end
        count = count + 1
        if k > max_idx then max_idx = k end
    end
    return count > 0 and max_idx == count
end

local function encode_value(val, seen)
    local tv = type(val)
    if val == nil then
        return "null"
    elseif tv == "boolean" then
        return val and "true" or "false"
    elseif tv == "number" then
        if val ~= val or val == math.huge or val == -math.huge then
            return "null"
        end
        if math.floor(val) == val and math.abs(val) < 1e15 then
            return string.format("%.0f", val)
        end
        return string.format("%.14g", val)
    elseif tv == "string" then
        return encode_string(val)
    elseif tv == "table" then
        if seen[val] then
            error("circular reference in json.encode")
        end
        seen[val] = true
        local res
        if is_array(val) then
            local parts = {}
            for i = 1, #val do
                parts[i] = encode_value(val[i], seen)
            end
            res = "[" .. table.concat(parts, ",") .. "]"
        else
            local parts = {}
            for k, v in pairs(val) do
                if type(k) == "string" or type(k) == "number" then
                    if v ~= nil then
                        parts[#parts + 1] = encode_string(tostring(k)) .. ":" .. encode_value(v, seen)
                    end
                end
            end
            res = "{" .. table.concat(parts, ",") .. "}"
        end
        seen[val] = nil
        return res
    else
        return encode_string(tostring(val))
    end
end

function json.encode(val)
    return encode_value(val, {})
end

-- Decoder
local function utf8_encode(code)
    if code <= 0x7F then
        return string.char(code)
    elseif code <= 0x7FF then
        return string.char(
            0xC0 + math.floor(code / 0x40),
            0x80 + (code % 0x40)
        )
    elseif code <= 0xFFFF then
        return string.char(
            0xE0 + math.floor(code / 0x1000),
            0x80 + (math.floor(code / 0x40) % 0x40),
            0x80 + (code % 0x40)
        )
    elseif code <= 0x10FFFF then
        return string.char(
            0xF0 + math.floor(code / 0x40000),
            0x80 + (math.floor(code / 0x1000) % 0x40),
            0x80 + (math.floor(code / 0x40) % 0x40),
            0x80 + (code % 0x40)
        )
    end
    return "?"
end

local decode_value

local function skip_ws(str, idx)
    local _, next_i = str:find("^[ \t\r\n]*", idx)
    return (next_i or idx - 1) + 1
end

local function decode_string(str, idx)
    local out = {}
    local i = idx + 1
    local len = #str
    while i <= len do
        local c = str:sub(i, i)
        if c == '"' then
            return table.concat(out), i + 1
        elseif c == "\\" then
            local esc = str:sub(i + 1, i + 1)
            if esc == '"' or esc == "\\" or esc == "/" then
                out[#out + 1] = esc
                i = i + 2
            elseif esc == "b" then out[#out + 1] = "\b"; i = i + 2
            elseif esc == "f" then out[#out + 1] = "\f"; i = i + 2
            elseif esc == "n" then out[#out + 1] = "\n"; i = i + 2
            elseif esc == "r" then out[#out + 1] = "\r"; i = i + 2
            elseif esc == "t" then out[#out + 1] = "\t"; i = i + 2
            elseif esc == "u" then
                local hex = str:sub(i + 2, i + 5)
                local code = tonumber(hex, 16)
                if not code then error("invalid unicode escape at " .. i) end
                i = i + 6
                if code >= 0xD800 and code <= 0xDBFF and str:sub(i, i + 1) == "\\u" then
                    local hex2 = str:sub(i + 2, i + 5)
                    local low = tonumber(hex2, 16)
                    if low and low >= 0xDC00 and low <= 0xDFFF then
                        code = 0x10000 + (code - 0xD800) * 0x400 + (low - 0xDC00)
                        i = i + 6
                    end
                end
                out[#out + 1] = utf8_encode(code)
            else
                error("invalid escape sequence at " .. i)
            end
        else
            local next_special = str:find('[\\"]', i)
            if not next_special then
                error("unterminated string at " .. idx)
            end
            out[#out + 1] = str:sub(i, next_special - 1)
            i = next_special
        end
    end
    error("unterminated string at " .. idx)
end

local function decode_number(str, idx)
    local s, e = str:find("^-?%d+%.?%d*[eE]?[+-]?%d*", idx)
    if not s then error("invalid number at " .. idx) end
    local num = tonumber(str:sub(s, e))
    if not num then error("invalid number at " .. idx) end
    return num, e + 1
end

local function decode_array(str, idx)
    local res = {}
    local i = skip_ws(str, idx + 1)
    if str:sub(i, i) == "]" then
        return res, i + 1
    end
    local n = 0
    while true do
        local val
        val, i = decode_value(str, i)
        n = n + 1
        res[n] = val
        i = skip_ws(str, i)
        local c = str:sub(i, i)
        if c == "]" then
            return res, i + 1
        elseif c == "," then
            i = skip_ws(str, i + 1)
        else
            error("expected ',' or ']' at " .. i)
        end
    end
end

local function decode_object(str, idx)
    local res = {}
    local i = skip_ws(str, idx + 1)
    if str:sub(i, i) == "}" then
        return res, i + 1
    end
    while true do
        if str:sub(i, i) ~= '"' then
            error("expected string key at " .. i)
        end
        local key
        key, i = decode_string(str, i)
        i = skip_ws(str, i)
        if str:sub(i, i) ~= ":" then
            error("expected ':' at " .. i)
        end
        i = skip_ws(str, i + 1)
        local val
        val, i = decode_value(str, i)
        res[key] = val
        i = skip_ws(str, i)
        local c = str:sub(i, i)
        if c == "}" then
            return res, i + 1
        elseif c == "," then
            i = skip_ws(str, i + 1)
        else
            error("expected ',' or '}' at " .. i)
        end
    end
end

decode_value = function(str, idx)
    idx = skip_ws(str, idx)
    local c = str:sub(idx, idx)
    if c == '"' then
        return decode_string(str, idx)
    elseif c == "{" then
        return decode_object(str, idx)
    elseif c == "[" then
        return decode_array(str, idx)
    elseif c == "t" and str:sub(idx, idx + 3) == "true" then
        return true, idx + 4
    elseif c == "f" and str:sub(idx, idx + 4) == "false" then
        return false, idx + 5
    elseif c == "n" and str:sub(idx, idx + 3) == "null" then
        return nil, idx + 4
    elseif c == "-" or (c >= "0" and c <= "9") then
        return decode_number(str, idx)
    else
        error("unexpected character '" .. c .. "' at " .. idx)
    end
end

function json.decode(str)
    if type(str) ~= "string" then
        error("expected string for json.decode")
    end
    local val, idx = decode_value(str, 1)
    idx = skip_ws(str, idx)
    if idx <= #str then
        error("trailing garbage at " .. idx)
    end
    return val
end

return json
