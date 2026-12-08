-- PDF form fields (AcroForm): text fields, check boxes, radio buttons,
-- choice fields and signature fields.
--
-- The command Formfield returns an empty box that carries the description
-- of the field in its properties. Nothing is written to the PDF at that
-- time, because the box may be typeset several times (tables measure their
-- cells and repeat head and foot) or be discarded. Object numbers, the
-- field tree and the appearance streams are created at shipout, for the
-- boxes that end up on the page (`process_page`). At the end, `acroform`
-- writes the remaining field objects and returns the /AcroForm dictionary.
--
-- A field with one widget is written as one object (field and widget
-- merged), because the macOS Preview app saves the value of a field with a
-- parent only in that case. A field that appears more than once must be
-- marked with shared="yes": then the field is a separate object and every
-- occurrence is a widget below it.
--
--  formfields.lua
--  speedata publisher
--
--  For a list of authors see `git blame'
--  See file COPYING in the root directory for license info.

file_start("publisher/formfields.lua")

local publisher = require("publisher")
local colors_module = require("publisher.colors")

---@class formfields_module
local M = {}

-- 1 bp in scaled points
local bp = 65781.76

-- Does the document have a signature field? Set by the Formfield command
-- and from the aux file of the previous run, before the pages with the
-- other fields are shipped out.
local has_signature = false

-- Inner distance between the border of a text field and its text, as
-- Acrobat uses it when it redraws a field.
local text_padding = 2 * bp

---@param sp number
---@return string
local function tobp(sp)
    local str = string.format("%.3f", sp / bp)
    str = string.gsub(str, "0+$", "")
    str = string.gsub(str, "%.$", "")
    if str == "-0" then
        return "0"
    end
    return str
end

-- A PDF text string as a literal string: printable ASCII stays readable,
-- everything else becomes UTF-16BE with BOM, every byte escaped octal.
-- (pdfcpu does not decode UTF-16 hex strings in field values.)
---@param str string
---@return string
local function pdfstring(str)
    if not string.find(str, "[^\32-\126]") then
        return "(" .. string.gsub(str, "[()\\]", "\\%0") .. ")"
    end
    local ret = { "\\376\\377" }
    for cp in string.utfvalues(str) do
        local units
        if cp < 0x10000 then
            units = { cp }
        else
            cp = cp - 0x10000
            units = { 0xD800 + (cp >> 10), 0xDC00 + (cp & 0x3FF) }
        end
        for _, u in ipairs(units) do
            ret[#ret + 1] = string.format("\\%03o\\%03o", u >> 8, u & 0xFF)
        end
    end
    return "(" .. table.concat(ret) .. ")"
end

-- A PDF name object (with the leading slash).
---@param str string
---@return string
local function pdfname(str)
    return "/"
        .. string.gsub(str, "[^%w%-%._]", function(c)
            return string.format("#%02X", string.byte(c))
        end)
end

---@param str string
---@return string
local function xml_escape(str)
    str = string.gsub(str, "&", "&amp;")
    str = string.gsub(str, "<", "&lt;")
    str = string.gsub(str, ">", "&gt;")
    str = string.gsub(str, '"', "&quot;")
    return str
end

-- Returns the color components of a color (for /MK and /DA) and the fill
-- and stroke operators, or nil for colors that have no components (spot
-- colors).
---@param colorname string
---@return string? components "r g b", "c m y k" or "g"
---@return string? operator rg, k or g
local function color_components(colorname)
    local colentry = colors_module.get_colentry_from_name(colorname, "black")
    if colentry.model == "spotcolor" then
        return nil
    end
    local fill = colentry.pdfstring_fill or colentry.pdfstring
    for _, op in ipairs({ "rg", "k", "g" }) do
        local comps = string.match(fill, "([%d%.%s]+)%s" .. op .. "%f[%s%z]")
        if comps then
            comps = string.gsub(comps, "^%s+", "")
            comps = string.gsub(comps, "%s+$", "")
            comps = string.gsub(comps, "%s+", " ")
            return comps, op
        end
    end
    return nil
end

---@param colorname string
---@return string
local function fill_operator(colorname)
    local comps, op = color_components(colorname)
    if comps and op then
        return comps .. " " .. op
    end
    return colors_module.get_colentry_from_name(colorname, "black").pdfstring_fill or "0 g"
end

---@param colorname string
---@return string
local function stroke_operator(colorname)
    local comps, op = color_components(colorname)
    if comps and op then
        return comps .. " " .. string.upper(op)
    end
    return colors_module.get_colentry_from_name(colorname, "black").pdfstring_stroking or "0 G"
end

---@alias FormfieldBorder {width: integer, style: string, color: string}

---@alias FormfieldOption {value: string, text: string}

---@class FormfieldSpec
---@field type "text"|"checkbox"|"radio"|"choice"|"signature"
---@field name string Fully qualified name.
---@field value string Start value (text, choice) or export value (check box, radio button).
---@field checked boolean
---@field tooltip? string
---@field readonly boolean
---@field required boolean
---@field multiline boolean
---@field list boolean Choice field shown as a list box instead of a combo box.
---@field editable boolean Combo box that accepts text that is not one of the options.
---@field options FormfieldOption[]
---@field maxlength? integer
---@field shared boolean
---@field hidden boolean Not shown and not printed, takes no space; for values to be read out.
---@field lock? "all"|string[] Signature field: the fields locked after signing (all or these names).
---@field fontfamily integer
---@field fontinstance integer
---@field fontsize integer
---@field ascender integer
---@field descender integer
---@field editfont "helvetica"|"embedded"
---@field color string
---@field backgroundcolor? string
---@field borders table<string, FormfieldBorder>
---@field width_given boolean
---@field height_given boolean
---@field minwidth integer
---@field fill_width? boolean
---@field fill_height? boolean
---@field lineinfo table Position in the layout and data file, for messages at shipout.

-- The distance between the bottom of a single line text field of height
-- `height` and the baseline of its text. Like Acrobat, the text is
-- centered vertically with the ascender and descender of the font.
---@param spec FormfieldSpec
---@param height integer
---@return integer
local function baseline_offset(spec, height)
    return math.round((height - spec.ascender - spec.descender) / 2 + spec.descender)
end

-- Sets height and depth of a field box with the total height `height`.
-- For a single line text field the baseline of the box is the baseline of
-- the text inside, so the text lines up with the surrounding text.
---@param box HlistNode
---@param spec FormfieldSpec
---@param height integer
local function set_vertical_size(box, spec, height)
    local depth
    if spec.type == "checkbox" or spec.type == "radio" then
        -- centered around the middle of the lower case letters
        depth = math.max(0, math.round(height / 2 - 0.25 * spec.fontsize))
    elseif spec.multiline or spec.list or spec.type == "signature" then
        depth = 0
    else
        depth = math.max(0, baseline_offset(spec, height))
    end
    box.height = height - depth
    box.depth = depth
end

local border_sides = { "top", "right", "bottom", "left" }

-- Reads background, borders and text color from the attributes and the
-- CSS rules. An attribute takes precedence over a CSS declaration, an
-- !important declaration over the attribute. Without any of them a field
-- has no border and no background.
---@param layoutxml table
---@param dataxml table
---@param spec FormfieldSpec
local function read_decoration(layoutxml, dataxml, spec)
    local read_attribute = publisher.attribute_helpers.read_attribute
    local rules, important = publisher.css:rules()
    local pick = publisher.css.pick
    local bgcolor = read_attribute(layoutxml, dataxml, "background-color", "string")
    bgcolor = pick(rules, important, "background-color", bgcolor)
    if bgcolor and bgcolor ~= "" and bgcolor ~= "transparent" and bgcolor ~= "none" then
        spec.backgroundcolor = bgcolor
    end
    local border_width = read_attribute(layoutxml, dataxml, "border-width", "length")
    local border_color = read_attribute(layoutxml, dataxml, "border-color", "string")
    local border_style = read_attribute(layoutxml, dataxml, "border-style", "string")
    spec.borders = {}
    for _, side in ipairs(border_sides) do
        local prefix = "border-" .. side
        local width = pick(rules, important, prefix .. "-width", border_width)
        local style = pick(rules, important, prefix .. "-style", border_style)
        local color = pick(rules, important, prefix .. "-color", border_color)
        -- an attribute border-width alone draws a solid border
        if not style and width and border_width then
            style = "solid"
        end
        style = style and string.lower(style)
        if style and style ~= "none" and style ~= "hidden" then
            local width_sp
            if width == nil or width == "medium" then
                width_sp = 3 * bp
            elseif width == "thin" then
                width_sp = bp
            elseif width == "thick" then
                width_sp = 5 * bp
            else
                width_sp = tex.sp(width) or 0
            end
            if color == nil or string.lower(color) == "currentcolor" then
                color = spec.color
            end
            if width_sp > 0 then
                spec.borders[side] = { width = width_sp, style = style, color = color }
            end
        end
    end
end

-- The Option command (in Formfield type="choice"): an entry of a combo box
-- or list box. The text is the contents of the element (literal text or
-- Value), the value what the form data contain; each defaults to the
-- other.
---@param layoutxml table
---@param dataxml table
---@return FormfieldOption
function M.option(layoutxml, dataxml)
    local value = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "value", "string")
    local parts = {}
    for _, child in ipairs(layoutxml) do
        if type(child) == "string" then
            parts[#parts + 1] = child
        end
    end
    local tab = publisher.dispatch.dispatch(layoutxml, dataxml)
    for _, elt in ipairs(tab) do
        if publisher.xml_helpers.elementname(elt) == "Value" then
            local contents = publisher.xml_helpers.element_contents(elt)
            if type(contents) == "table" then
                parts[#parts + 1] = publisher.xml_helpers.xml_stringvalue(contents)
            elseif contents ~= nil then
                parts[#parts + 1] = tostring(contents)
            end
        end
    end
    local text = table.concat(parts)
    text = string.gsub(text, "^%s+", "")
    text = string.gsub(text, "%s+$", "")
    text = string.gsub(text, "%s+", " ")
    if text == "" then
        text = value or ""
    end
    return { value = value or text, text = text }
end

-- Runs the children of a choice field and returns its options.
---@param layoutxml table
---@param dataxml table
---@return FormfieldOption[]
function M.collect_options(layoutxml, dataxml)
    local ret = {}
    local tab = publisher.dispatch.dispatch(layoutxml, dataxml)
    for _, elt in ipairs(tab) do
        if publisher.xml_helpers.elementname(elt) == "Option" then
            ret[#ret + 1] = publisher.xml_helpers.element_contents(elt)
        end
    end
    return ret
end

-- The Formfield command. Returns an empty box with the field description
-- in its properties.
---@param layoutxml table
---@param dataxml table
---@return HlistNode?
function M.formfield(layoutxml, dataxml)
    local read_attribute = publisher.attribute_helpers.read_attribute
    local typ = read_attribute(layoutxml, dataxml, "type", "string", "text")
    if typ ~= "text" and typ ~= "checkbox" and typ ~= "radio" and typ ~= "choice" and typ ~= "signature" then
        main.log("error", "Formfield: unknown type, using text", "type", typ, publisher.lineinfo())
        typ = "text"
    end
    local name = read_attribute(layoutxml, dataxml, "name", "string")
    if not name or name == "" then
        main.log("error", "Formfield: attribute name missing or empty", publisher.lineinfo())
        return nil
    end
    for _, part in ipairs(string.explode(name, ".")) do
        if part == "" then
            main.log("error", "Formfield: empty part in field name", "name", name, publisher.lineinfo())
            return nil
        end
    end

    local fontfamilyname = read_attribute(layoutxml, dataxml, "fontfamily", "string")
    local colorname = read_attribute(layoutxml, dataxml, "color", "string")
    local css = publisher.css:style({ color = colorname ~= nil, fontfamily = fontfamilyname ~= nil })
    local base = publisher.current_fontfamily
    if fontfamilyname then
        base = publisher.fonts.lookup_fontfamily_name_number[fontfamilyname]
        if not base then
            main.log("error", "Formfield: font family not found", "fontfamily", fontfamilyname, publisher.lineinfo())
            base = publisher.current_fontfamily
        end
    end
    if not base or base == 0 then
        base = publisher.fonts.lookup_fontfamily_name_number["text"] or 1
    end
    local fontfamily = publisher.cssstyle.inherit_fontfamily(css, base)
    local own_rules = publisher.css:rules()

    ---@type FormfieldSpec
    local spec = {
        type = typ,
        name = name,
        value = read_attribute(layoutxml, dataxml, "value", "string", typ == "checkbox" and "Yes" or ""),
        checked = read_attribute(layoutxml, dataxml, "checked", "boolean", "no") == true,
        tooltip = read_attribute(layoutxml, dataxml, "tooltip", "string"),
        readonly = read_attribute(layoutxml, dataxml, "readonly", "boolean", "no") == true,
        required = read_attribute(layoutxml, dataxml, "required", "boolean", "no") == true,
        multiline = read_attribute(layoutxml, dataxml, "multiline", "boolean", "no") == true,
        list = read_attribute(layoutxml, dataxml, "list", "boolean", "no") == true,
        editable = read_attribute(layoutxml, dataxml, "editable", "boolean", "no") == true,
        options = {},
        maxlength = read_attribute(layoutxml, dataxml, "maxlength", "number"),
        shared = read_attribute(layoutxml, dataxml, "shared", "boolean", "no") == true,
        hidden = read_attribute(layoutxml, dataxml, "hidden", "boolean", "no") == true,
        fontfamily = fontfamily,
        fontinstance = publisher.fonts.get_fontinstance(fontfamily, "normal"),
        editfont = (fontfamilyname or own_rules["font-family"]) and "embedded" or "helvetica",
        color = css.color or colorname or "black",
        -- set below
        fontsize = 0,
        ascender = 0,
        descender = 0,
        borders = {},
        width_given = false,
        height_given = false,
        minwidth = 0,
        lineinfo = { publisher.lineinfo() },
    }
    if spec.type == "checkbox" and spec.value == "" then
        spec.value = "Yes"
    end
    if spec.type == "radio" and spec.value == "" then
        main.log("error", "Formfield: a radio button needs a value", "name", name, publisher.lineinfo())
        return nil
    end
    if (spec.type == "checkbox" or spec.type == "radio") and spec.value == "Off" then
        main.log("error", "Formfield: Off is not allowed as the value of a button", publisher.lineinfo())
        return nil
    end
    if spec.type ~= "text" then
        spec.multiline = false
    end
    if spec.type == "signature" then
        has_signature = true
        if spec.value ~= "" then
            main.log("warn", "Formfield: a signature field has no value, ignored", "name", name, publisher.lineinfo())
            spec.value = ""
        end
        if spec.shared then
            main.log("warn", "Formfield: a signature field cannot be shared", "name", name, publisher.lineinfo())
            spec.shared = false
        end
        local lock = read_attribute(layoutxml, dataxml, "lock", "string")
        if lock == "all" then
            spec.lock = "all"
        elseif lock and string.find(lock, "%S") then
            spec.lock = {}
            for fieldname in string.gmatch(lock, "%S+") do
                spec.lock[#spec.lock + 1] = fieldname
            end
        end
    end
    if spec.type ~= "choice" then
        spec.list = false
        spec.editable = false
    elseif spec.list and spec.editable then
        main.log("warn", "Formfield: a list box cannot be editable", "name", name, publisher.lineinfo())
        spec.editable = false
    end
    if spec.type == "choice" then
        spec.options = M.collect_options(layoutxml, dataxml)
        if #spec.options == 0 then
            main.log("warn", "Formfield: choice field without options", "name", name, publisher.lineinfo())
        end
        if spec.value ~= "" and not spec.editable then
            local found = false
            for _, opt in ipairs(spec.options) do
                if opt.value == spec.value then
                    found = true
                    break
                end
            end
            if not found then
                main.log(
                    "warn",
                    "Formfield: value is not one of the options, nothing selected",
                    "name",
                    name,
                    "value",
                    spec.value,
                    publisher.lineinfo()
                )
                spec.value = ""
            end
        end
    end
    local fnt = font.getfont(spec.fontinstance)
    spec.fontsize = fnt.size
    spec.ascender = fnt.ascender or math.round(fnt.size * 0.8)
    spec.descender = fnt.descender or math.round(fnt.size * 0.2)
    if spec.tooltip == "" then
        spec.tooltip = nil
    end
    read_decoration(layoutxml, dataxml, spec)
    if publisher.options.format == "PDF/UA" and not spec.tooltip and not spec.hidden then
        main.log("error", "Formfield: PDF/UA requires a tooltip", "name", name, publisher.lineinfo())
    end
    if
        publisher.options.format == "PDF/A-3"
        and not spec.hidden
        and spec.editfont == "helvetica"
        and (spec.type == "text" or spec.type == "choice")
    then
        main.log(
            "error",
            "Formfield: PDF/A requires an embedded editing font, set fontfamily",
            "name",
            name,
            publisher.lineinfo()
        )
    end

    local width = read_attribute(layoutxml, dataxml, "width", "width_sp")
    local height = read_attribute(layoutxml, dataxml, "height", "height_sp")
    local minwidth = read_attribute(layoutxml, dataxml, "minwidth", "length_sp")
    spec.width_given = width ~= nil
    spec.height_given = height ~= nil
    spec.minwidth = minwidth or (2 * spec.fontsize)

    if spec.type == "checkbox" or spec.type == "radio" then
        width = width or height or spec.fontsize
        height = height or width
    elseif spec.type == "signature" then
        width = width or (15 * spec.fontsize)
        height = height or (4 * spec.fontsize)
    else
        width = width or (10 * spec.fontsize)
        if not height then
            if spec.multiline then
                local fam = publisher.fonts.lookup_fontfamily_number_instance[fontfamily]
                height = 3 * fam.baselineskip + 2 * text_padding
            elseif spec.list then
                local lines = math.max(1, math.min(#spec.options, 5))
                height = lines * (spec.ascender + spec.descender) + 2 * text_padding
            else
                height = math.round(1.5 * spec.fontsize)
            end
        end
    end

    local box = node.new("hlist") --[[@as HlistNode]]
    box.dir = "TLT"
    if spec.hidden then
        -- takes no space, the widget has an empty rectangle
        box.width, box.height, box.depth = 0, 0, 0
    else
        box.width = width
        set_vertical_size(box, spec, height)
    end
    publisher.attribute_helpers.setprop(box, "formfield", spec)
    -- In a paragraph the line grows if the field is higher than the line.
    publisher.attribute_helpers.setprop(box, "inlineblock", true)
    return box
end

-- Called by the table for a Formfield directly in Td: a text field, choice
-- field or signature field without width fills the cell horizontally,
-- without height vertically. Until the
-- column widths are known, the field counts with its minimum width.
---@param box Node
function M.prepare_cell_field(box)
    local spec = publisher.attribute_helpers.getprop(box, "formfield")
    if not spec or spec.hidden or spec.type == "checkbox" or spec.type == "radio" then
        return
    end
    if not spec.width_given then
        spec.fill_width = true
        box.width = spec.minwidth
    end
    if not spec.height_given then
        spec.fill_height = true
    end
end

-- Returns true if `n` is a field box that fills the width of its cell.
---@param n Node
---@return boolean
function M.fills_width(n)
    local spec = publisher.attribute_helpers.getprop(n, "formfield")
    return spec ~= nil and spec.fill_width == true
end

-- Returns the field box that fills the height of its cell, if `n` is one
-- or is a line of the cell that contains one (the table wraps every line
-- of a cell in a box with glue for the alignment).
---@param n Node
---@return HlistNode? field
---@return HlistNode? line
local function height_filler(n)
    local spec = publisher.attribute_helpers.getprop(n, "formfield")
    if spec then
        if spec.fill_height then
            return n --[[@as HlistNode]]
        end
        return nil
    end
    if n.id ~= node.id("hlist") then
        return nil
    end
    local child = n.list
    while child do
        spec = publisher.attribute_helpers.getprop(child, "formfield")
        if spec and spec.fill_height then
            local field = child --[[@as HlistNode]]
            local line = n --[[@as HlistNode]]
            return field, line
        end
        child = child.next
    end
    return nil
end

-- Gives the fields that fill a cell vertically the height that is left in
-- the cell. `head` is the list of the cell contents, `height` the inner
-- height of the cell.
---@param head Node?
---@param height integer
function M.fill_cell_height(head, height)
    local natural = 0
    local fillers = {}
    local n = head
    while n do
        if n.id == node.id("hlist") or n.id == node.id("vlist") or n.id == node.id("rule") then
            natural = natural + n.height + n.depth
            local field, line = height_filler(n)
            if field then
                fillers[#fillers + 1] = { field, line }
            end
        elseif n.id == node.id("glue") then
            natural = natural + n.width
        elseif n.id == node.id("kern") then
            natural = natural + n.kern
        end
        n = n.next
    end
    local extra = height - natural
    if #fillers == 0 or extra <= 0 then
        return
    end
    local each = extra // #fillers
    for _, filler in ipairs(fillers) do
        local box, line = filler[1], filler[2]
        local spec = publisher.attribute_helpers.getprop(box, "formfield")
        set_vertical_size(box, spec, box.height + box.depth + each)
        if line then
            line.height = math.max(line.height, box.height)
            line.depth = math.max(line.depth, box.depth)
        end
    end
end

-- Fields by fully qualified name, and in order of first appearance.
---@type table<string, table>
local fields = {}
local field_order = {}

-- The name tree: "a.b.c" gives the inner nodes "a" and "a.b" and the
-- terminal field "c".
local roots = {}
local inner_by_path = {}
local inner_order = {}

-- Font instances used as editing fonts.
---@type table<integer, boolean>
local dr_fonts = {}

-- The standard fonts used in /DA. Only these go into /DR: Acrobat warns
-- before signing about every font that is not embedded.
local uses_helvetica, uses_zapf = false, false

-- Number of shipped out pages so far.
local shipout_count = 0

-- Returns the inner node for the first `n` parts of `parts`, creating the
-- missing ones. Returns nil and the conflicting name if a part of the path
-- is already a terminal field.
---@param parts string[]
---@param n integer
---@return table? node
---@return string? conflict
local function inner_node(parts, n)
    local parent, path
    for i = 1, n do
        path = path and (path .. "." .. parts[i]) or parts[i]
        if fields[path] then
            return nil, path
        end
        local nd = inner_by_path[path]
        if not nd then
            nd = { partial = parts[i], objnum = pdf.reserveobj(), kids = {}, parent = parent }
            inner_by_path[path] = nd
            inner_order[#inner_order + 1] = nd
            if parent then
                parent.kids[#parent.kids + 1] = nd.objnum
            else
                roots[#roots + 1] = nd.objnum
            end
        end
        parent = nd
    end
    return parent
end

-- The /DA string of a field.
---@param spec FormfieldSpec
---@return string
local function default_appearance(spec)
    if spec.type == "checkbox" or spec.type == "radio" then
        uses_zapf = true
        return string.format("(/ZaDb 0 Tf %s)", fill_operator(spec.color))
    end
    local fontname = "/Helv"
    if spec.editfont == "helvetica" then
        uses_helvetica = true
    else
        fontname = string.format("/SPF%d", spec.fontinstance)
        dr_fonts[spec.fontinstance] = true
    end
    return string.format("(%s %s Tf %s)", fontname, tobp(spec.fontsize), fill_operator(spec.color))
end

-- The entries of the field dictionary (without /Kids).
---@param f table
---@return string
local function field_entries(f)
    local spec = f.spec
    local t = {}
    t[#t + 1] = "/T " .. pdfstring(f.partial)
    if f.parent then
        t[#t + 1] = string.format("/Parent %d 0 R", f.parent.objnum)
    end
    local flags = 0
    if spec.readonly then
        flags = flags | 1
    end
    if spec.required then
        flags = flags | 2
    end
    if spec.type == "checkbox" then
        t[#t + 1] = "/FT/Btn"
        local state = spec.checked and pdfname(spec.value) or "/Off"
        t[#t + 1] = string.format("/V %s /DV %s", state, state)
    elseif spec.type == "radio" then
        t[#t + 1] = "/FT/Btn"
        -- Radio, NoToggleToOff
        flags = flags | 32768 | 16384
        local state = f.selected and pdfname(f.selected) or "/Off"
        t[#t + 1] = string.format("/V %s /DV %s", state, state)
    elseif spec.type == "signature" then
        -- The viewer writes the value (the signature dictionary) when
        -- signing. /Lock names the fields that are locked afterwards.
        t[#t + 1] = "/FT/Sig"
        if spec.lock == "all" then
            t[#t + 1] = "/Lock << /Type/SigFieldLock /Action/All >>"
        elseif spec.lock then
            local names = {}
            for i, fieldname in ipairs(spec.lock) do
                names[i] = pdfstring(fieldname)
            end
            t[#t + 1] = "/Lock << /Type/SigFieldLock /Action/Include /Fields [" .. table.concat(names, " ") .. "] >>"
        end
    elseif spec.type == "choice" then
        t[#t + 1] = "/FT/Ch"
        if not spec.list then
            -- Combo
            flags = flags | 131072
            if spec.editable then
                flags = flags | 262144
            end
        end
        local opt = {}
        for _, o in ipairs(spec.options) do
            if o.value == o.text then
                opt[#opt + 1] = pdfstring(o.text)
            else
                opt[#opt + 1] = string.format("[%s %s]", pdfstring(o.value), pdfstring(o.text))
            end
        end
        t[#t + 1] = "/Opt [" .. table.concat(opt, " ") .. "]"
        if spec.value ~= "" then
            t[#t + 1] = string.format("/V %s /DV %s", pdfstring(spec.value), pdfstring(spec.value))
            -- the selected entry of a list box, as Acrobat writes it
            for i, o in ipairs(spec.options) do
                if spec.list and o.value == spec.value then
                    t[#t + 1] = string.format("/I [%d]", i - 1)
                    break
                end
            end
        end
    else
        t[#t + 1] = "/FT/Tx"
        if spec.multiline then
            flags = flags | 4096
        end
        t[#t + 1] = string.format("/V %s /DV %s", pdfstring(spec.value), pdfstring(spec.value))
        if spec.maxlength then
            t[#t + 1] = string.format("/MaxLen %d", spec.maxlength)
        end
    end
    t[#t + 1] = "/Ff " .. flags
    if spec.type ~= "signature" then
        t[#t + 1] = "/DA " .. default_appearance(spec)
    end
    if spec.tooltip then
        t[#t + 1] = "/TU " .. pdfstring(spec.tooltip)
    end
    return table.concat(t, " ")
end

-- A circle around (cx, cy) as a PDF path (four Bézier curves).
---@param cx number
---@param cy number
---@param r number
---@return string
local function circle(cx, cy, r)
    local k = 0.5523 * r
    return string.format(
        "%s %s m %s %s %s %s %s %s c %s %s %s %s %s %s c %s %s %s %s %s %s c %s %s %s %s %s %s c h",
        tobp(cx + r),
        tobp(cy),
        tobp(cx + r),
        tobp(cy + k),
        tobp(cx + k),
        tobp(cy + r),
        tobp(cx),
        tobp(cy + r),
        tobp(cx - k),
        tobp(cy + r),
        tobp(cx - r),
        tobp(cy + k),
        tobp(cx - r),
        tobp(cy),
        tobp(cx - r),
        tobp(cy - k),
        tobp(cx - k),
        tobp(cy - r),
        tobp(cx),
        tobp(cy - r),
        tobp(cx + k),
        tobp(cy - r),
        tobp(cx + r),
        tobp(cy - k),
        tobp(cx + r),
        tobp(cy)
    )
end

-- Returns the first border of a field and the number of sides that have
-- one.
---@param spec FormfieldSpec
---@return FormfieldBorder?
---@return integer
local function first_border(spec)
    local first, count = nil, 0
    for _, side in ipairs(border_sides) do
        if spec.borders[side] then
            first = first or spec.borders[side]
            count = count + 1
        end
    end
    return first, count
end

-- Background and border of a radio button: a circle. Only the first
-- border counts.
---@param spec FormfieldSpec
---@param w integer
---@param h integer
---@return string
local function round_decoration(spec, w, h)
    local t = {}
    local r = math.min(w, h) / 2
    local b = first_border(spec)
    if spec.backgroundcolor then
        t[#t + 1] = string.format("q %s %s f Q", fill_operator(spec.backgroundcolor), circle(w / 2, h / 2, r))
    end
    if b then
        t[#t + 1] = string.format(
            "q %s %s w %s S Q",
            stroke_operator(b.color),
            tobp(b.width),
            circle(w / 2, h / 2, r - b.width / 2)
        )
    end
    return table.concat(t, " ")
end

-- Background and borders as PDF operators in the coordinates of the
-- appearance stream (origin in the lower left corner).
---@param spec FormfieldSpec
---@param w integer
---@param h integer
---@return string
local function decoration(spec, w, h)
    local t = {}
    if spec.type == "radio" then
        return round_decoration(spec, w, h)
    end
    if spec.backgroundcolor then
        t[#t + 1] = string.format("q %s 0 0 %s %s re f Q", fill_operator(spec.backgroundcolor), tobp(w), tobp(h))
    end
    for _, side in ipairs(border_sides) do
        local b = spec.borders[side]
        if b then
            local bw = b.width
            -- the line along the side, inside the box
            local x1, y1, x2, y2
            if side == "top" then
                x1, y1, x2, y2 = 0, h - bw / 2, w, h - bw / 2
            elseif side == "bottom" then
                x1, y1, x2, y2 = 0, bw / 2, w, bw / 2
            elseif side == "left" then
                x1, y1, x2, y2 = bw / 2, 0, bw / 2, h
            else
                x1, y1, x2, y2 = w - bw / 2, 0, w - bw / 2, h
            end
            local dash = ""
            if b.style == "dashed" then
                dash = string.format("[%s] 0 d ", tobp(3 * bw))
            elseif b.style == "dotted" then
                dash = string.format("1 J [0 %s] 0 d ", tobp(2 * bw))
            end
            t[#t + 1] = string.format(
                "q %s %s w %s%s %s m %s %s l S Q",
                stroke_operator(b.color),
                tobp(bw),
                dash,
                tobp(x1),
                tobp(y1),
                tobp(x2),
                tobp(y2)
            )
        end
    end
    return table.concat(t, " ")
end

-- Background and border of a text field or choice field are visible on
-- the screen only, not in print: the printed form looks like a paper form
-- with the values filled in. They are drawn in an annotation of their own
-- below the widget, not in the appearance of the field. The annotation
-- has no print flag and belongs to an optional content group that is off
-- for printing: macOS PDFKit (Preview, Skim) ignores the group, Acrobat
-- ignores the print flag of watermark annotations. Check boxes and radio
-- buttons keep their border in print, a mark without its box would make
-- no sense on paper, and so do signature fields: their border or line
-- shows on paper where to sign. PDF/A and PDF/UA forbid annotations that are not
-- printed and the automatic switching of the group (/AS), PDF/X has no
-- form fields; there the decoration stays in the appearance and is
-- printed. A form with a signature field gets no optional content group
-- (see screen_decoration_annot).
---@param spec FormfieldSpec
---@return boolean
local function screen_decoration(spec)
    if spec.hidden or spec.type == "checkbox" or spec.type == "radio" or spec.type == "signature" then
        return false
    end
    local format = publisher.options.format
    return format ~= "PDF/A-3" and format ~= "PDF/UA" and not string.match(format, "^PDF/X")
end

-- The decoration for the appearance stream of a field, empty if the
-- decoration is drawn on the page.
---@param spec FormfieldSpec
---@param w integer
---@param h integer
---@return string
local function appearance_decoration(spec, w, h)
    if screen_decoration(spec) then
        return ""
    end
    return decoration(spec, w, h)
end

-- /MK and /BS of a widget: background and border for viewers that redraw
-- the field. /MK knows only one border, so the first border found counts.
-- With the decoration on the page, /MK has no background and border, so
-- a viewer that redraws the field does not draw them into the
-- appearance, which would be printed.
---@param spec FormfieldSpec
---@return string
local function widget_characteristics(spec)
    local mk = {}
    local bs = ""
    if spec.hidden or screen_decoration(spec) then
        -- hidden fields have no appearance; text fields and choice fields
        -- with the decoration on the page have no /CA
        return ""
    end
    if spec.backgroundcolor then
        local comps = color_components(spec.backgroundcolor)
        if comps then
            mk[#mk + 1] = "/BG [" .. comps .. "]"
        end
    end
    local first, count = first_border(spec)
    if first then
        local comps = color_components(first.color)
        if comps then
            mk[#mk + 1] = "/BC [" .. comps .. "]"
        end
        local style = "/S"
        if count == 1 and spec.borders.bottom then
            style = "/U"
        elseif first.style == "dashed" or first.style == "dotted" then
            style = string.format("/D /D [%s]", tobp(3 * first.width))
        end
        bs = string.format(" /BS << /W %s /S %s >>", tobp(first.width), style)
    end
    if spec.type == "checkbox" then
        -- ZapfDingbats: a cross
        mk[#mk + 1] = "/CA (8)"
    elseif spec.type == "radio" then
        -- ZapfDingbats: a dot
        mk[#mk + 1] = "/CA (l)"
    end
    if #mk == 0 then
        return bs
    end
    return "/MK << " .. table.concat(mk, " ") .. " >>" .. bs
end

---@param mode integer
---@param data string
---@return PdfLiteralWhatsitNode
local function literal(mode, data)
    local lit = node.new("whatsit", "pdf_literal") --[[@as PdfLiteralWhatsitNode]]
    lit.mode = mode
    lit.data = data
    return lit
end

-- The value of a multi line text field, broken into lines of `width`.
---@param spec FormfieldSpec
---@param width integer
---@return Node? vlist
local function multiline_value(spec, width)
    local head
    for line in string.gmatch(spec.value .. "\n", "(.-)\r?\n") do
        local par = publisher.par:new(nil, "formfield")
        par:append(line == "" and "\u{00A0}" or line, { fontfamily = spec.fontfamily })
        local v = par:format(width, {
            fontfamily = spec.fontfamily,
            textformat = publisher.textformats.__leftaligned,
        })
        if head then
            node.insert_after(head, node.tail(head), v)
        else
            head = v
        end
    end
    return head and node.vpack(head)
end

-- The lines of a list box, one per option, `lineheight` apart.
---@param spec FormfieldSpec
---@param width integer
---@param lineheight integer
---@return Node? vlist
local function list_lines(spec, width, lineheight)
    local head
    for _, opt in ipairs(spec.options) do
        local line = node.hpack(publisher.nodes.mknodes(opt.text, { fontfamily = spec.fontfamily }))
        line.width = width
        line.height = spec.ascender
        line.depth = lineheight - spec.ascender
        if head then
            node.insert_after(head, node.tail(head), line)
        else
            head = line
        end
    end
    return head and node.vpack(head)
end

-- The text a combo box shows: the text of the selected option, or the
-- value itself if it is not one of the options (editable combo box).
---@param spec FormfieldSpec
---@return string
local function choice_text(spec)
    for _, opt in ipairs(spec.options) do
        if opt.value == spec.value then
            return opt.text
        end
    end
    return spec.value
end

-- The normal appearance of a text field or a choice field: the value
-- typeset by the publisher, saved as a form XObject. Returns its object
-- number.
---@param box HlistNode
---@param spec FormfieldSpec
---@return integer
local function text_appearance(box, spec)
    local w, h = box.width, box.height + box.depth
    local highlight = ""
    local lineheight = spec.ascender + spec.descender
    if spec.list then
        for i, opt in ipairs(spec.options) do
            if opt.value == spec.value and spec.value ~= "" then
                -- the selection color of Acrobat
                highlight = string.format(
                    "0.6 0.757 0.855 rg %s %s %s %s re f ",
                    tobp(bp),
                    tobp(h - text_padding - i * lineheight),
                    tobp(w - 2 * bp),
                    tobp(lineheight)
                )
                break
            end
        end
    end
    local opening = string.format(
        "%s /Tx BMC q %s %s %s %s re W n %s%s",
        appearance_decoration(spec, w, h),
        tobp(bp),
        tobp(bp),
        tobp(w - 2 * bp),
        tobp(h - 2 * bp),
        highlight,
        fill_operator(spec.color)
    )
    -- mode 1 (page): the coordinates are those of the XObject. Unlike
    -- mode 2 (direct), it ends a text object (BT/ET) first; the closing
    -- Q EMC must not end up inside BT/ET, Acrobat then shows nothing.
    local head = literal(1, opening)
    local kern = node.new("kern") --[[@as KernNode]]
    kern.kern = text_padding
    node.insert_after(head, head, kern)
    local apbox = node.new("hlist") --[[@as HlistNode]]
    apbox.dir = "TLT"
    apbox.width = w
    local text = spec.type == "choice" and choice_text(spec) or spec.value
    local v
    if spec.list then
        v = list_lines(spec, w - 2 * text_padding, lineheight)
    elseif text ~= "" and spec.multiline then
        v = multiline_value(spec, w - 2 * text_padding)
    elseif text ~= "" then
        local glyphs = publisher.nodes.mknodes(text, { fontfamily = spec.fontfamily })
        node.insert_after(head, kern, node.hpack(glyphs))
    end
    if v then
        -- top of the text at the top padding, the box has no depth
        v.shift = v.height - (h - text_padding)
        node.insert_after(head, kern, v)
    end
    node.insert_after(head, node.tail(head), literal(1, "Q EMC"))
    apbox.list = head
    apbox.height = box.height
    apbox.depth = box.depth
    return tex.saveboxresource(apbox, nil, nil, true)
end

-- The contents of the appearances of a check box or radio button for the
-- states on and off, as PDF operators.
---@param box HlistNode
---@param spec FormfieldSpec
---@return string on
---@return string off
local function button_contents(box, spec)
    local w, h = box.width, box.height + box.depth
    local deco = appearance_decoration(spec, w, h)
    local mark
    if spec.type == "radio" then
        mark = string.format("q %s %s f Q", fill_operator(spec.color), circle(w / 2, h / 2, math.min(w, h) / 4))
    else
        mark = string.format(
            "q %s %s w 1 J %s %s m %s %s l %s %s m %s %s l S Q",
            stroke_operator(spec.color),
            tobp(math.max(0.08 * math.min(w, h), 0.5 * bp)),
            tobp(w * 0.25),
            tobp(h * 0.25),
            tobp(w * 0.75),
            tobp(h * 0.75),
            tobp(w * 0.25),
            tobp(h * 0.75),
            tobp(w * 0.75),
            tobp(h * 0.25)
        )
    end
    return deco .. " " .. mark, deco
end

-- The appearances of a check box or radio button for the states on and
-- off as form XObjects. Returns their object numbers.
---@param box HlistNode
---@param spec FormfieldSpec
---@return integer on
---@return integer off
local function button_appearances(box, spec)
    local w, h = box.width, box.height + box.depth
    local attr = string.format("/Type/XObject /Subtype/Form /BBox [0 0 %s %s] /Resources << >>", tobp(w), tobp(h))
    local on, off = button_contents(box, spec)
    local offnum = pdf.immediateobj("stream", off, attr)
    return pdf.immediateobj("stream", on, attr), offnum
end

-- The appearance of an unsigned signature field: its background and
-- border. When signing, the viewer replaces it with its own appearance.
-- Returns the object number of the form XObject.
---@param box HlistNode
---@param spec FormfieldSpec
---@return integer
local function signature_appearance(box, spec)
    local w, h = box.width, box.height + box.depth
    local attr = string.format("/Type/XObject /Subtype/Form /BBox [0 0 %s %s] /Resources << >>", tobp(w), tobp(h))
    return pdf.immediateobj("stream", decoration(spec, w, h), attr)
end

-- PDF/X has no interactive fields: the field is output with its initial
-- appearance as page content.
local pdfx_warned = false

---@param box HlistNode
---@param spec FormfieldSpec
local function appearance_only(box, spec)
    if not pdfx_warned then
        pdfx_warned = true
        main.log(
            "warn",
            "Formfield: PDF/X has no form fields, only their appearance is output",
            table.unpack(spec.lineinfo)
        )
    end
    if spec.type == "checkbox" or spec.type == "radio" then
        local on, off = button_contents(box, spec)
        -- mode 0: relative to the current position (left end of the baseline)
        box.list = literal(0, string.format("q 1 0 0 1 0 %s cm %s Q", tobp(-box.depth), spec.checked and on or off))
    elseif spec.type == "signature" then
        local ops = decoration(spec, box.width, box.height + box.depth)
        box.list = literal(0, string.format("q 1 0 0 1 0 %s cm %s Q", tobp(-box.depth), ops))
    else
        local n = tex.useboxresource(text_appearance(box, spec))
        if n then
            box.list = n
        end
    end
end

-- Registers a field on its first widget. Returns the field or nil if the
-- widget must be dropped.
---@param spec FormfieldSpec
---@return table?
local function get_field(spec)
    local f = fields[spec.name]
    if f then
        if f.type ~= spec.type then
            main.log(
                "error",
                "Formfield: name used with different types, field omitted",
                "name",
                spec.name,
                "types",
                f.type .. ", " .. spec.type,
                table.unpack(spec.lineinfo)
            )
            return nil
        end
        if not f.separate then
            main.log(
                "error",
                'Formfield: name used more than once, field omitted. Use shared="yes" for a field that appears several times.',
                "name",
                spec.name,
                table.unpack(spec.lineinfo)
            )
            return nil
        end
        return f
    end
    if inner_by_path[spec.name] then
        main.log(
            "error",
            "Formfield: name is also the beginning of another field name, field omitted",
            "name",
            spec.name,
            table.unpack(spec.lineinfo)
        )
        return nil
    end
    local parts = string.explode(spec.name, ".")
    local parent, conflict = inner_node(parts, #parts - 1)
    if conflict then
        main.log(
            "error",
            "Formfield: the beginning of the name is another field, field omitted",
            "name",
            spec.name,
            "field",
            conflict,
            table.unpack(spec.lineinfo)
        )
        return nil
    end
    f = {
        name = spec.name,
        partial = parts[#parts],
        parent = parent,
        type = spec.type,
        -- field and widgets are separate objects (more than one widget)
        separate = spec.shared or spec.type == "radio",
        spec = spec,
        widgets = {},
    }
    if f.separate then
        f.objnum = pdf.reserveobj()
    end
    fields[spec.name] = f
    field_order[#field_order + 1] = f
    if parent then
        parent.kids[#parent.kids + 1] = function()
            return f.objnum
        end
    else
        roots[#roots + 1] = function()
            return f.objnum
        end
    end
    return f
end

-- The optional content group of the decoration, off for printing.
---@type integer?
local screen_ocg

-- Called when the aux file of the previous run lists a signature field.
function M.expect_signature()
    has_signature = true
end

-- Returns true if the document has a signature field (for the aux file).
---@return boolean
function M.has_signature()
    for _, f in ipairs(field_order) do
        if f.type == "signature" then
            return true
        end
    end
    return false
end

-- Background and border of a field as an annotation that is not printed
-- (see screen_decoration). The subtype Watermark is not interactive and is
-- not listed as a comment. Returns the annotation node or nil if the field
-- has no decoration.
--
-- Before signing, Acrobat checks the document for content that can change
-- its appearance and warns about any optional content group (codes 1009
-- and 4000). So a form with a signature field has no group: Acrobat then
-- prints the decoration, the other viewers follow the print flag.
---@param box HlistNode
---@param spec FormfieldSpec
---@return Node?
local function screen_decoration_annot(box, spec)
    local ops = decoration(spec, box.width, box.height + box.depth)
    if ops == "" then
        return nil
    end
    local decobox = node.new("hlist") --[[@as HlistNode]]
    decobox.dir = "TLT"
    decobox.width, decobox.height, decobox.depth = box.width, box.height, box.depth
    -- mode 1 (page): the coordinates are those of the XObject
    decobox.list = literal(1, ops)
    local index = tex.saveboxresource(decobox, nil, nil, true)
    local oc = ""
    if not has_signature then
        if not screen_ocg then
            screen_ocg = pdf.immediateobj(
                "<< /Type /OCG /Name (Form field decoration) "
                    .. "/Usage << /View << /ViewState /ON >> /Print << /PrintState /OFF >> >> >>"
            )
        end
        oc = string.format(" /OC %d 0 R", screen_ocg)
    end
    local annot = node.new("whatsit", "pdf_annot") --[[@as PdfAnnotWhatsitNode]]
    annot.width, annot.height, annot.depth = box.width, box.height, box.depth
    -- /F 192: read only and locked, not printed
    annot.data = string.format("/Subtype/Watermark /F 192%s /AP << /N %d 0 R >>", oc, index)
    return annot
end

-- Turns a field box on the page into a widget annotation.
---@param box HlistNode
---@param spec FormfieldSpec
local function make_widget(box, spec)
    if string.match(publisher.options.format, "^PDF/X") then
        if not spec.hidden then
            appearance_only(box, spec)
        end
        return
    end
    local f = get_field(spec)
    if not f then
        return
    end
    local widget_objnum = pdf.reserveobj("annot")
    local ap
    if spec.hidden then
        -- no appearance: the rectangle is empty
        ap = ""
    elseif spec.type == "radio" then
        -- In a group, only one button can be on.
        local on_state = spec.checked
        if spec.checked then
            if f.selected == nil then
                f.selected = spec.value
            elseif f.selected ~= spec.value then
                main.log(
                    "warn",
                    "Formfield: more than one radio button of a group checked, using the first",
                    "name",
                    spec.name,
                    "value",
                    spec.value,
                    table.unpack(spec.lineinfo)
                )
                on_state = false
            end
        end
        local on, off = button_appearances(box, spec)
        ap = string.format(
            "/AP << /N << %s %d 0 R /Off %d 0 R >> >> /AS %s",
            pdfname(spec.value),
            on,
            off,
            on_state and pdfname(spec.value) or "/Off"
        )
    elseif spec.type == "signature" then
        ap = string.format("/AP << /N %d 0 R >>", signature_appearance(box, spec))
    elseif spec.type == "checkbox" then
        local on, off = button_appearances(box, spec)
        ap = string.format(
            "/AP << /N << %s %d 0 R /Off %d 0 R >> >> /AS %s",
            pdfname(spec.value),
            on,
            off,
            spec.checked and pdfname(spec.value) or "/Off"
        )
    else
        ap = string.format("/AP << /N %d 0 R >>", text_appearance(box, spec))
    end
    local mk = widget_characteristics(spec)
    local annot = node.new("whatsit", "pdf_annot") --[[@as PdfAnnotWhatsitNode]]
    annot.width = box.width
    annot.height = box.height
    annot.depth = box.depth
    annot.objnum = widget_objnum
    if publisher.options.format == "PDF/UA" and not spec.hidden then
        -- The structure element Form refers to the widget, the widget to the
        -- structure element through the parent tree. The structure element
        -- is placed into the tree when the page is shipped out (see
        -- publisher.find_role_attributes).
        local structelem = pdf.reserveobj()
        mk = mk .. string.format(" /StructParent %d", #publisher.struct_root_numtree)
        publisher.struct_root_numtree[#publisher.struct_root_numtree + 1] = setmetatable(
            { string.format("%d 0 R", structelem) },
            {
                __tostring = function(tbl)
                    return rawget(tbl, 1)
                end,
            }
        )
        publisher.attribute_helpers.setprop(box, "formstruct", { obj = structelem, widget = widget_objnum })
    end
    -- /F 4: print, /F 2: hidden. PDF/A forbids hidden annotations; there
    -- the empty rectangle alone keeps the field invisible.
    local flags = (spec.hidden and publisher.options.format ~= "PDF/A-3") and 2 or 4
    if f.separate then
        -- /TU belongs to the field, but pdf.js reads it only from the widget.
        local tu = spec.tooltip and (" /TU " .. pdfstring(spec.tooltip)) or ""
        annot.data = string.format("/Subtype/Widget /Parent %d 0 R /F %d %s %s%s", f.objnum, flags, ap, mk, tu)
    else
        f.objnum = widget_objnum
        annot.data = string.format("/Subtype/Widget /F %d %s %s %s", flags, ap, mk, field_entries(f))
    end
    -- The annotation comes first: its position is the left edge of the box.
    if box.list then
        box.list = node.insert_before(box.list, box.list, annot)
    else
        box.list = annot
    end
    -- The decoration comes before the widget in /Annots, so it is drawn
    -- below it.
    local deco = screen_decoration(spec) and screen_decoration_annot(box, spec)
    if deco then
        box.list = node.insert_before(box.list, box.list, deco)
    end
    f.widgets[#f.widgets + 1] = {
        value = spec.type == "radio" and spec.value or nil,
        objnum = widget_objnum,
        shipout = shipout_count,
        width = box.width,
        height = box.height + box.depth,
    }
end

-- Walks the page and turns every field box into a widget annotation.
---@param head Node?
local function walk(head)
    while head do
        if head.id == node.id("hlist") or head.id == node.id("vlist") then
            local spec = publisher.attribute_helpers.getprop(head, "formfield")
            if spec then
                ---@cast head HlistNode
                make_widget(head, spec)
            else
                walk(head.list)
            end
        end
        head = head.next
    end
end

-- Called for every page right before `tex.shipout`.
---@param nodelist Node The page box.
function M.process_page(nodelist)
    shipout_count = shipout_count + 1
    walk(nodelist)
end

-- An editing font of our own. LuaTeX writes a ToUnicode map only for the
-- characters used in the document, even with embedding="full". A viewer
-- then cannot map typed characters to glyphs. So the whole font program is
-- embedded once more, with widths and a complete ToUnicode map built from
-- the font's cmap. CIDs are glyph ids.
---@type table<integer, integer>
local editfonts = {}

---@param cp integer
---@return string
local function utf16hex(cp)
    if cp < 0x10000 then
        return string.format("%04X", cp)
    end
    cp = cp - 0x10000
    return string.format("%04X%04X", 0xD800 + (cp >> 10), 0xDC00 + (cp & 0x3FF))
end

---@param instance integer
---@return integer objnum of the Type0 font
local function editfont_objnum(instance)
    if editfonts[instance] then
        return editfonts[instance]
    end
    local f = publisher.fonts.used_fonts[instance]
    local face, fnt = f.face, f.font
    local upem = face:get_upem()
    local scale = 1000 / upem
    local nglyphs = face:get_glyph_count()
    local widths = {}
    for gid = 0, nglyphs - 1 do
        widths[#widths + 1] = math.round(fnt:get_glyph_h_advance(gid) * scale)
    end
    local gid_uni = {}
    for _, uni in next, face:collect_unicodes() do
        local gid = fnt:get_nominal_glyph(uni)
        if gid and (not gid_uni[gid] or uni < gid_uni[gid]) then
            gid_uni[gid] = uni
        end
    end
    local gids = {}
    for gid in pairs(gid_uni) do
        gids[#gids + 1] = gid
    end
    table.sort(gids)
    local cmap = {
        "/CIDInit /ProcSet findresource begin 12 dict begin begincmap",
        "/CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def",
        "/CMapName /Adobe-Identity-UCS def /CMapType 2 def",
        "1 begincodespacerange <0000> <FFFF> endcodespacerange",
    }
    for i = 1, #gids, 100 do
        local last = math.min(i + 99, #gids)
        cmap[#cmap + 1] = string.format("%d beginbfchar", last - i + 1)
        for j = i, last do
            cmap[#cmap + 1] = string.format("<%04X> <%s>", gids[j], utf16hex(gid_uni[gids[j]]))
        end
        cmap[#cmap + 1] = "endbfchar"
    end
    cmap[#cmap + 1] = "endcmap CMapName currentdict /CMap defineresource pop end end"
    local tounicode = pdf.obj({ type = "stream", string = table.concat(cmap, "\n"), immediate = true })

    local filename = f.filename
    local fh = assert(io.open(filename, "rb"))
    local filesize = fh:seek("end")
    fh:close()
    local truetype = f.format == "truetype" or string.match(string.lower(filename), "%.ttf$")
    local fontfile
    if truetype then
        fontfile = pdf.obj({ type = "stream", file = filename, immediate = true, attr = "/Length1 " .. filesize })
    else
        fontfile = pdf.obj({ type = "stream", file = filename, immediate = true, attr = "/Subtype /OpenType" })
    end
    local ext = fnt:get_h_extents()
    local asc = math.round((ext and ext.ascender or 800) * scale)
    local desc = math.round((ext and ext.descender or -200) * scale)
    local psname = string.gsub(face:get_name(6) or "EditFont", "[^%w%-]", "")
    local descriptor = pdf.immediateobj(
        string.format(
            "<< /Type/FontDescriptor /FontName /%s /Flags 32 /FontBBox [-500 %d 1500 %d] /ItalicAngle 0 /Ascent %d /Descent %d /CapHeight %d /StemV 80 /%s %d 0 R >>",
            psname,
            desc,
            asc,
            asc,
            desc,
            asc,
            truetype and "FontFile2" or "FontFile3",
            fontfile
        )
    )
    local cidfont = pdf.immediateobj(
        string.format(
            "<< /Type/Font /Subtype/%s /BaseFont /%s /CIDSystemInfo << /Registry (Adobe) /Ordering (Identity) /Supplement 0 >> /FontDescriptor %d 0 R /W [0 [%s]] %s >>",
            truetype and "CIDFontType2" or "CIDFontType0",
            psname,
            descriptor,
            table.concat(widths, " "),
            truetype and "/CIDToGIDMap /Identity" or ""
        )
    )
    local type0 = pdf.immediateobj(
        string.format(
            "<< /Type/Font /Subtype/Type0 /BaseFont /%s /Encoding /Identity-H /DescendantFonts [%d 0 R] /ToUnicode %d 0 R >>",
            psname,
            cidfont,
            tounicode
        )
    )
    editfonts[instance] = type0
    return type0
end

---@param list (integer|fun():integer)[]
---@return string
local function refs(list)
    local t = {}
    for i, n in ipairs(list) do
        if type(n) == "function" then
            n = n()
        end
        t[i] = string.format("%d 0 R", n)
    end
    return "[" .. table.concat(t, " ") .. "]"
end

-- Writes the list of fields (for tests) to `filename`.
---@param filename string
local function dump(filename)
    local lines = { '<?xml version="1.0" encoding="UTF-8"?>', "<formfields>" }
    for _, f in ipairs(field_order) do
        local spec = f.spec
        local attrs = {
            string.format('name="%s"', xml_escape(f.name)),
            string.format('type="%s"', spec.type),
        }
        if spec.type == "checkbox" then
            attrs[#attrs + 1] = string.format('value="%s"', xml_escape(spec.value))
            attrs[#attrs + 1] = string.format('checked="%s"', spec.checked and "yes" or "no")
        elseif spec.type == "radio" then
            attrs[#attrs + 1] = string.format('value="%s"', xml_escape(f.selected or "Off"))
        elseif spec.type ~= "signature" then
            attrs[#attrs + 1] = string.format('value="%s"', xml_escape(spec.value))
        end
        for _, flag in ipairs({ "readonly", "required", "multiline", "list", "editable", "shared", "hidden" }) do
            if spec[flag] then
                attrs[#attrs + 1] = flag .. '="yes"'
            end
        end
        if spec.maxlength then
            attrs[#attrs + 1] = string.format('maxlength="%d"', spec.maxlength)
        end
        if spec.lock then
            local lock = spec.lock == "all" and "all" or table.concat(spec.lock --[[@as string[] ]], " ")
            attrs[#attrs + 1] = string.format('lock="%s"', xml_escape(lock))
        end
        if spec.tooltip then
            attrs[#attrs + 1] = string.format('tooltip="%s"', xml_escape(spec.tooltip))
        end
        if spec.type == "text" or spec.type == "choice" then
            attrs[#attrs + 1] = string.format('editfont="%s"', spec.editfont)
        end
        lines[#lines + 1] = "  <field " .. table.concat(attrs, " ") .. ">"
        for _, opt in ipairs(spec.options) do
            lines[#lines + 1] =
                string.format('    <option value="%s" text="%s"/>', xml_escape(opt.value), xml_escape(opt.text))
        end
        for _, wd in ipairs(f.widgets) do
            lines[#lines + 1] = string.format(
                '    <widget page="%s"%s width="%s" height="%s"/>',
                tostring(publisher.pagenum_tbl[wd.shipout] or wd.shipout),
                wd.value and string.format(' value="%s"', xml_escape(wd.value)) or "",
                tobp(wd.width),
                tobp(wd.height)
            )
        end
        lines[#lines + 1] = "  </field>"
    end
    lines[#lines + 1] = "</formfields>"
    local fh = io.open(filename, "w")
    if not fh then
        main.log("error", "Cannot open file for writing", "filename", filename)
        return
    end
    fh:write(table.concat(lines, "\n"))
    fh:write("\n")
    fh:close()
    main.log("info", "Form fields written", "filename", filename)
end

-- Warns about names in the lock list of a signature field that are not the
-- full name of a field. Only known at the end, because
-- the locked fields may come after the signature field.
---@param f table
local function check_lock_names(f)
    local lock = f.spec.lock
    if type(lock) ~= "table" then
        return
    end
    for _, fieldname in ipairs(lock) do
        if not fields[fieldname] then
            main.log(
                "warn",
                "Formfield: field to lock not found",
                "name",
                f.name,
                "field",
                fieldname,
                table.unpack(f.spec.lineinfo)
            )
        end
    end
end

-- Writes all field objects that are not written yet and returns the value
-- of /AcroForm for the catalog, or nil if there are no fields.
---@return string?
function M.acroform()
    if publisher.options.dumpformfields then
        dump(tex.jobname .. "-formfields.xml")
    end
    if #field_order == 0 then
        return nil
    end
    for _, nd in ipairs(inner_order) do
        local parent = nd.parent and string.format(" /Parent %d 0 R", nd.parent.objnum) or ""
        pdf.obj({
            type = "raw",
            objnum = nd.objnum,
            immediate = true,
            string = string.format("<< /T %s%s /Kids %s >>", pdfstring(nd.partial), parent, refs(nd.kids)),
        })
    end
    for _, f in ipairs(field_order) do
        if f.separate then
            local kids = {}
            for i, wd in ipairs(f.widgets) do
                kids[i] = wd.objnum
            end
            pdf.obj({
                type = "raw",
                objnum = f.objnum,
                immediate = true,
                string = "<< " .. field_entries(f) .. " /Kids " .. refs(kids) .. " >>",
            })
        end
    end

    -- SignaturesExist: viewers offer signing without searching the fields
    local sigflags = ""
    for _, f in ipairs(field_order) do
        if f.type == "signature" then
            sigflags = " /SigFlags 1"
            check_lock_names(f)
        end
    end
    if sigflags ~= "" and screen_ocg then
        -- fields were shipped out before the signature field was known
        main.log(
            "warn",
            "Formfield: the form has a signature field, run the publisher again so that Acrobat does not warn when signing"
        )
    end
    local drfonts = {}
    -- the default for fields without /DA, all fields have their own
    local da = ""
    if uses_helvetica then
        local helvetica =
            pdf.immediateobj("<< /Type/Font /Subtype/Type1 /BaseFont/Helvetica /Encoding/WinAnsiEncoding >>")
        drfonts[#drfonts + 1] = string.format("/Helv %d 0 R", helvetica)
        da = " /DA (/Helv 0 Tf 0 g)"
    end
    if uses_zapf then
        local zapf = pdf.immediateobj("<< /Type/Font /Subtype/Type1 /BaseFont/ZapfDingbats >>")
        drfonts[#drfonts + 1] = string.format("/ZaDb %d 0 R", zapf)
    end
    local instances = {}
    for instance in pairs(dr_fonts) do
        instances[#instances + 1] = instance
    end
    table.sort(instances)
    for _, instance in ipairs(instances) do
        drfonts[#drfonts + 1] = string.format("/SPF%d %d 0 R", instance, editfont_objnum(instance))
    end
    local dr = ""
    if #drfonts > 0 then
        dr = " /DR << /Font << " .. table.concat(drfonts, " ") .. " >> >>"
    end
    return string.format("<< /Fields %s%s%s%s >>", refs(roots), dr, da, sigflags)
end

-- Returns the value of /OCProperties for the catalog, or nil if no field
-- has a decoration that is not printed. The group is off when printing
-- (/AS with the print event), so viewers follow its /Usage.
---@return string?
function M.ocproperties()
    if not screen_ocg then
        return nil
    end
    return string.format(
        "<< /OCGs [%d 0 R] /D << /Name (Default) /ON [%d 0 R] /AS [ "
            .. "<< /Event /View /OCGs [%d 0 R] /Category [/View] >> "
            .. "<< /Event /Print /OCGs [%d 0 R] /Category [/Print] >> ] >> >>",
        screen_ocg,
        screen_ocg,
        screen_ocg,
        screen_ocg
    )
end

file_end("publisher/formfields.lua")

return M
