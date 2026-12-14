-- This file contains the code for the user commands. They are called from publisher#dispatch.
--
--  commands.lua
--  speedata publisher
--
--  For a list of authors see `git blame'
--  See file COPYING in the root directory for license info.

file_start("commands.lua")

local publisher = require("publisher")

require("publisher.fonts")
local tabular_module = require("publisher.tabular")
local spotcolors = require("spotcolors")
local metadata = require("publisher.metadata")
local colors_module = require("publisher.colors")
local html_lists = require("html.lists")
local links_module = require("publisher.links")
local metapost = require("publisher.metapost")
local grid_module = require("publisher.grid")
local formfields = require("publisher.formfields")
do_luafile("css.lua")

---@alias LayoutCommand fun(layoutxml: table, dataxml: table, opts?: any): any
-- Standard signature for all entries in the global `commands` table:
-- they are dispatched from `dispatch.lua` for each layout XML element.

-- Returns six log-key values describing the current layout location, or
-- `nil` for the legacy XPath parser. Used as `lineinfo(layoutxml)` in
-- error messages from individual commands.
---@param layout table Layout XML element.
---@return string?, any?, string?, any?, string?, any?
local function lineinfo(layout)
    return "line", layout[".__line"], "file", layout[".__file"], "page", publisher.current_pagenumber
end

-- This module contains the commands in the layout file (the tags).
-- Every field is invoked by `dispatch()` with the matching layout XML
-- element and the current data XML context.
---@type table<string, LayoutCommand>
---@diagnostic disable-next-line: lowercase-global
commands = {}

-- A
-- -----
-- Insert a hyperlink into the PDF.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.a(layoutxml, dataxml)
    local interaction = (publisher.options.interaction ~= false)

    local tab = publisher.dispatch.dispatch(layoutxml, dataxml)
    local eltname = publisher.xml_helpers.elementname(tab[1])
    if not interaction then
        return tab
    end
    local bordercolor = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "bordercolor", "string")
    local description = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "description", "string", "-")
    local href = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "href", "string")
    local link = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "link", "string")
    local page = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "page", "number")
    local embedded = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "embedded", "string")
    local structelemobjnum = pdf.reserveobj()
    local hyperlink_index
    if embedded then
        -- hyperlinks, options, filename, page, link, bordercolor
        links_module.hlembed(publisher.options, embedded, page, link, bordercolor)
    elseif link then
        links_module.hllink(publisher.options, link, bordercolor)
        hyperlink_index = links_module.count()
        if publisher.options.format == "PDF/UA" then
            links_module.set_fields(hyperlink_index, {
                ["/StructParent "] = #publisher.struct_root_numtree,
                ["/Contents "] = publisher.utf8_to_utf16_string_pdf(description),
            })
            local tbl = setmetatable({ string.format("%d 0 R", structelemobjnum) }, {
                __tostring = function(tbl)
                    return rawget(tbl, 1)
                end,
            })
            publisher.struct_root_numtree[#publisher.struct_root_numtree + 1] = tbl
        end
    elseif href then
        links_module.hlurl(publisher.options, href, bordercolor)
        hyperlink_index = links_module.count()
        if publisher.options.format == "PDF/UA" then
            links_module.set_fields(hyperlink_index, {
                ["/StructParent "] = #publisher.struct_root_numtree,
                ["/Contents "] = publisher.utf8_to_utf16_string_pdf(description),
            })
            local tbl = setmetatable({ string.format("%d 0 R", structelemobjnum) }, {
                __tostring = function(tbl)
                    return rawget(tbl, 1)
                end,
            })
            publisher.struct_root_numtree[#publisher.struct_root_numtree + 1] = tbl
        end
    elseif page then
        links_module.hlpage(publisher.options, page, bordercolor)
    else
        main.log("warn", "A: You must provide either href, link, page or embedded attribute", lineinfo(layoutxml))
        local p = publisher.par:new(nil, "a")
        return p
    end
    hyperlink_index = hyperlink_index or links_module.count()

    if eltname == "Image" or eltname == "Box" or eltname == "Barcode" then
        local c
        if eltname == "Image" then
            c = tab[1].contents[1]
        else
            c = tab[1].contents
        end
        local ai = publisher.structure_tree.get_action_node(3)
        ai.data = links_module.annotation_data(publisher.options, hyperlink_index)

        local stl = node.new("whatsit", "pdf_start_link")
        stl.action = ai
        stl.width = -1073741824
        stl.height = -1073741824
        stl.depth = -1073741824

        local enl = node.new("whatsit", "pdf_end_link")
        local shift_up, shift_left =
            node.get_attribute(c, publisher.att_shift_up), node.get_attribute(c, publisher.att_shift_left)
        c = node.insert_after(c, c, enl)
        c = node.insert_before(c, c, stl)
        c = node.hpack(c)
        node.set_attribute(c, publisher.att_shift_left, shift_left)
        node.set_attribute(c, publisher.att_shift_up, shift_up)
        node.set_attribute(c, publisher.att_dontadjustlineheight, 1)
        return c
    else
        local p = publisher.par:new(nil, "a")
        local ch = hyperlink_index
        -- One structure element for the whole link, even if it has several
        -- children (`<U>`, `<Value>`, ...).
        local rolecounter
        if publisher.options.format == "PDF/UA" then
            publisher.rolecounter = publisher.rolecounter + 1
            rolecounter = publisher.rolecounter
        end
        for _, j in ipairs(tab) do
            local c = publisher.xml_helpers.element_contents(j)
            local params = { hyperlink = ch }
            if publisher.options.format == "PDF/UA" then
                params.role = publisher.structure_tree.get_rolenum("Link")
                params.structelemobjnum = structelemobjnum
                params.rolecounter = rolecounter
                params.parent = 0
            end
            p:append(c, params)
        end

        return p
    end
end

-- Action
-- ------
-- Create a whatsit node of type `user_defined`. The action
-- `AddToList` is not well tested. Actions are
-- processed  after page ship out. The idea behind that is that we don't
-- really know in advance which elements are put on a page and which are
-- broken to the next page. This way we can find out exactly where something
-- is  placed.
-- Helper: convert Mark contents into whatsit nodes appended to a par
-- Appends a `Mark` whatsit list to the par object so the mark fires when
-- the paragraph reaches the corresponding line during shipout.
---@param p table Par object (from par.lua).
---@param mark_contents table Mark element contents.
---@return nil
local function append_mark_to_par(p, mark_contents)
    for _, v in ipairs(mark_contents) do
        local n = node.new("whatsit", "user_defined")
        if v.append == true then
            n.user_id = publisher.user_defined_mark_append -- a magic number
        else
            n.user_id = publisher.user_defined_mark
        end
        n.type = 115 -- type 115: "value is a string"
        n.value = v.selection
        if v.pdftarget then
            local d = publisher.structure_tree.mkstringdest("mark" .. tostring(v.selection))
            if v.shiftup ~= nil then
                d = node.hpack(d)
                d.shift = -1 * tex.sp(v.shiftup)
            end
            p:append(d)
        end
        p:append(n)
    end
end

-- Helper: create a par from Mark contents (used when Mark appears directly)
-- Wraps a Mark element's contents into a fresh par object so it can be
-- inserted between paragraphs in the output stream.
---@param mark_contents table
---@return table par
local function mark_to_par(mark_contents)
    local p = publisher.par:new(nil, "action")
    append_mark_to_par(p, mark_contents)
    return p
end

-- Helper: create a zero-width hbox from Mark contents (for PlaceObject context)
-- Wraps a Mark element's contents into a zero-size hbox so it can be
-- inserted between inline objects in the output stream.
---@param mark_contents table
---@return Node hbox
local function mark_to_hbox(mark_contents)
    local head
    local tail
    for _, v in ipairs(mark_contents) do
        local n = node.new("whatsit", "user_defined")
        if v.append == true then
            n.user_id = publisher.user_defined_mark_append
        else
            n.user_id = publisher.user_defined_mark
        end
        n.type = 115
        n.value = v.selection
        if v.pdftarget then
            local d = publisher.structure_tree.mkstringdest("mark" .. tostring(v.selection))
            if v.shiftup ~= nil then
                d = node.hpack(d)
                d.shift = -1 * tex.sp(v.shiftup)
            end
            if head then
                tail.next = d
                tail = d
            else
                head = d
                tail = d
            end
        end
        if head then
            tail.next = n
            tail = n
        else
            head = n
            tail = n
        end
    end
    local hbox = node.hpack(head, 0, "exactly")
    return hbox
end

commands.mark_to_par = mark_to_par
commands.mark_to_hbox = mark_to_hbox

---@param layoutxml table
---@param dataxml table
---@return any
function commands.action(layoutxml, dataxml)
    local tab = publisher.dispatch.dispatch(layoutxml, dataxml)
    local p = publisher.par:new(nil, "action")

    for _, j in ipairs(tab) do
        local eltname = publisher.xml_helpers.elementname(j)
        if eltname == "AddToList" then
            local n = node.new("whatsit", "user_defined")
            n.user_id = publisher.user_defined_addtolist
            n.type = 100 -- type 100: "value is a number"
            n.value = publisher.xml_helpers.element_contents(j) -- pointer to the function (int)
            p:append(n)
        elseif eltname == "Mark" then
            append_mark_to_par(p, publisher.xml_helpers.element_contents(j))
        end
    end
    return p
end

-- AddToList -- obsolete (2.9.3)
-- ---------
-- Return a number. This number is an index to the table `publisher.user_defined_functions` and the value
-- is a function that sets a key of another table.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.add_to_list(layoutxml, dataxml)
    local key = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "key", "string")
    local listname = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "list", "string")
    local selection = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "select", "string")

    local value = publisher.xpath.parse(dataxml, selection, layoutxml[".__ns"])
    local var = publisher.xpath.get_variable(listname)
    if not var then
        var = {}
    end
    publisher.xpath.set_variable(listname, var)

    local udef = publisher.user_defined_functions
    udef[udef.last + 1] = function()
        var[#var + 1] = { key, value }
    end
    udef.last = udef.last + 1
    return udef.last
end

-- AddSearchpath
-- -------------
-- Add the given path to the global search path for image loading etc.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.add_searchpath(layoutxml, dataxml)
    local selection = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "select", "xpathraw")
    if not selection then
        main.log("error", "AddSearchpath: Can't add an empty search path")
        return
    end
    selection = table_textvalue(selection)
    if not lfs.isdir(selection) then
        main.log("error", string.format("AddSearchpath: The path %q does not exist", selection))
        return
    end
    main.log("info", "Add search path", "path", selection)
    kpse.add_dir(selection)
end

-- Attribute
-- ---------
-- Create an attribute to be used in a XML structure. The XML structure can be formed via
-- Element and Attribute commands and written to disk with SaveDataset.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.attribute(layoutxml, dataxml)
    local selection = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "select", "xpath")
    local attname = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "name", "string")

    if not selection then
        return { [".__type"] = "attribute", [attname] = "" }
    end
    -- Escaping the xpath.textvalue makes & into &amp; etc.
    local ret
    ret = { [".__type"] = "attribute", [attname] = publisher.xpath.string_value(selection) }
    return ret
end

---@param layoutxml table
---@param dataxml table
---@return any
function commands.attachfile(layoutxml, dataxml)
    -- destfilename is optional. It defaults to "factur-x.xml" when attaching a
    -- ZUGFeRD file version 2, "ZUGFeRD-invoice.xml" in version 1 or to the
    -- input file name otherwise.
    local inputfilename = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "filename", "string")
    local selection = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "select", "xpathraw")
    local destfilename = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "name", "string")
    local filetype =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "type", "string", "application/octet-stream")

    local filecontents
    local modificationtime
    if selection ~= nil then
        filecontents = publisher.xml_helpers.xml_to_string(selection[1], 0)
        modificationtime = os.time()
    else
        if not inputfilename then
            main.log("error", "AttachFile: You must provide either a filename or select attribute")
            return
        end
        local path = kpse.find_file(inputfilename)
        if path == nil then
            main.log("error", "Cannot find file", "filename", inputfilename)
            return
        end
        local stat = lfs.attributes(path)
        local filename_extension = inputfilename:match("^.*%.(.+)$"):lower()
        if filetype ~= "ZUGFeRD invoice" then
            destfilename = destfilename or inputfilename
            if destfilename:match("^.*%.(.+)$") == nil then
                main.log("warn", "AttachFile: name attribute has no file extension, take from source.")
                destfilename = string.format("%s.%s", destfilename, filename_extension)
            end
        end
        modificationtime = stat.modification
        local attachfile, msg = io.open(path, "rb")
        if attachfile == nil then
            main.log("error", string.format("could not read file %s", msg))
            return
        end
        filecontents = attachfile:read("*all")
        attachfile:close()
    end

    if filetype == "ZUGFeRD invoice" then
        publisher.options.format = "PDF/A-3"
        if not publisher.pro then
            main.log("error", "attaching ZUGReRD files need a pro plan")
            publisher.has_pro_error = true
            return nil
        end
        local info = metadata.zugferd_info(filecontents)
        if not info then
            return nil
        end
        publisher.options.default_zugferdfile = info.filename

        if not destfilename then
            main.log(
                "info",
                "AttachFile: no filename provided, using the default.",
                "default",
                publisher.options.default_zugferdfile
            )
            destfilename = publisher.options.default_zugferdfile
        end
    end

    if not destfilename then
        main.log("error", "AttachFile: you must provide a file name")
    end

    local description = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "description", "string")
    metadata.attach_file_pdf(
        filecontents,
        description,
        filetype,
        modificationtime,
        destfilename,
        publisher.filespecnumbers
    )
end

-- AtPageCreation
-- -------------
-- Run these commands when a page is created (as soon as the first element is written to it).
-- You can add header/footer and other repeating elements. These commands are
-- not executed when encountered, rather in `publisher#setup_page()`.
---@param layoutxml table
---@param _dataxml table
---@return any
function commands.atpagecreation(layoutxml, _dataxml)
    return layoutxml
end

-- AtPageShipout
-- -------------
-- Run these commands when a page is ready to be put in
-- the PDF. You can add header/footer. These commands are
-- not executed when encountered, rather in `publisher#new_page()`.
---@param layoutxml table
---@param _dataxml table
---@return any
function commands.atpageshipout(layoutxml, _dataxml)
    return layoutxml
end

-- Barcode
-- -------
-- Create a EAN 13 barcode. The width of the barcode depends on the font
-- given in `fontface` (or the default `text`).
---@param layoutxml table
---@param dataxml table
---@return any
function commands.barcode(layoutxml, dataxml)
    if not publisher.pro then
        main.log("error", "barcodes and qr codes need a pro plan")
        publisher.has_pro_error = true
        return nil
    end
    local colorname = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "color", "string", "black")
    local eclevel = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "eclevel", "string")
    local fontname = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "fontface", "string")
    local fontfamilyname =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "fontfamily", "string", fontname)
    local height = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "height", "height_sp")
    local keepfontsize = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "keepfontsize", "boolean", "no")
    local overshoot = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "overshoot", "number")
    local selection = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "select", "xpath")
    local showtext = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "showtext", "boolean", "yes")
    local typ = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "type", "string")
    local width = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "width", "length_sp")
    if fontname then
        main.log(
            "warn",
            "Barcode/fontface is deprecated and will be removed in version 5. Please use fontfamily instead"
        )
    end

    if not width then
        local maxwidth
        maxwidth = dataxml.vars["__maxwidth"]
        width = maxwidth
    end

    local fontfamily
    if fontfamilyname then
        fontfamily = publisher.fonts.lookup_fontfamily_name_number[fontfamilyname]
        if not fontfamily then
            main.log("error", string.format("Fontfamily %q not found.", fontfamilyname or "???"))
            fontfamily = 1
        end
    else
        fontfamily = 1
    end
    if typ == "Code128" then
        return publisher.barcodes.code128(width, height, fontfamily, selection, showtext)
    elseif typ == "EAN13" then
        return publisher.barcodes.ean13(width, height, fontfamily, selection, showtext, overshoot, keepfontsize)
    elseif typ == "QRCode" then
        if eclevel == "L" then
            eclevel = 1
        elseif eclevel == "M" then
            eclevel = 2
        elseif eclevel == "Q" then
            eclevel = 3
        elseif eclevel == "H" then
            eclevel = 4
        else
            eclevel = nil
        end
        return publisher.barcodes.qrcode(width, height, selection, eclevel, colorname)
    else
        main.log("error", string.format("Unknown barcode type %q", typ or "?"))
    end
end

-- Bold text (`<B>`)
-- -------------------
-- Set the contents of this element in boldface
---@param layoutxml table
---@param dataxml table
---@return any
function commands.bold(layoutxml, dataxml)
    local p = publisher.par:new(nil, "b")
    local tab = publisher.dispatch.dispatch(layoutxml, dataxml)
    for _, j in ipairs(tab) do
        local c = publisher.xml_helpers.element_contents(j)
        p:append(c, {
            bold = 1,
            role = 0,
        })
    end

    return p
end

-- Br
-- ---
-- Insert a newline
---@param _layoutxml table
---@param _dataxml table
---@return any
function commands.br(_layoutxml, _dataxml)
    local a = publisher.par:new(nil, "br")
    a:append("\n", {})
    return a
end

-- Box
-- ----
-- Draw a rectangular filled area
---@param layoutxml table
---@param dataxml table
---@return any
function commands.box(layoutxml, dataxml)
    local bleed = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "bleed", "string")
    local border_color = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "border-color", "string")
    local border_width = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "border-width", "length")
    local colorname = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "background-color", "string")
    colorname = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "backgroundcolor", "string", colorname)
    local graphic = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "graphic", "string")
    local height = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "height", "length")
    local valign = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "vertical-align", "string")
    local width = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "width", "length")

    local css_rules, css_important = publisher.css:rules()
    colorname = publisher.css.pick(css_rules, css_important, "background-color", colorname) or "black"

    local attribute = {
        ["padding-top"] = "length",
        ["padding-right"] = "length",
        ["padding-bottom"] = "length",
        ["padding-left"] = "length",
    }

    -- Todo: document length or number
    if tonumber(width) ~= nil then
        width = publisher.current_grid:width_sp(width)
    else
        width = tex.sp(width)
    end
    if tonumber(height) ~= nil then
        height = publisher.current_grid:height_sp(height)
    else
        height = tex.sp(height)
    end
    if width == nil or height == nil then
        main.log("error", "Box: could not parse width or height", lineinfo(layoutxml))
        return
    end

    local tab = {}

    local tmpattr
    for attname, atttyp in pairs(attribute) do
        tmpattr = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, attname, atttyp)
        tab[attname] = publisher.css.pick(css_rules, css_important, attname, tmpattr)
    end

    if tab["padding-top"] then
        tab.padding_top = tex.sp(tab["padding-top"])
    end
    if tab["padding-bottom"] then
        tab.padding_bottom = tex.sp(tab["padding-bottom"])
    end
    if tab["padding-left"] then
        tab.padding_left = tex.sp(tab["padding-left"])
    end
    if tab["padding-right"] then
        tab.padding_right = tex.sp(tab["padding-right"])
    end

    if graphic then
        local instr = metapost.boxgraphic(width, height, graphic)
        if not instr then
            main.log("error", "Could not create metapost image", "graphic", graphic)
            return
        end

        local bx = node.hpack(instr, width, "exactly")
        bx.height = height
        local vbox = node.vpack(bx)
        return vbox
    end

    local shift_left, shift_up = 0, 0

    if tab.padding_left then
        width = width - tab.padding_left
        shift_left = shift_left - tab.padding_left
    end
    if tab.padding_right then
        width = width - tab.padding_right
    end

    if tab.padding_bottom then
        height = height - tab.padding_bottom
    end
    if tab.padding_top then
        height = height - tab.padding_top
        shift_up = shift_up - tab.padding_top
    end

    if bleed then
        local trim = publisher.options.trim or 0
        if bleed == "auto" then
            local col, row
            col = dataxml.vars["__column"]
            row = dataxml.vars["__row"]
            if col == 0 then
                if width == publisher.options.pagewidth then
                    width = width + trim
                end
                width = width + trim
                shift_left = trim
            elseif publisher.options.pagewidth - col - width < 100 then
                width = width + trim
            end

            if row == 0 then
                if height == publisher.options.pageheight then
                    height = height + trim
                end
                height = height + trim
                shift_up = trim
            elseif publisher.options.pageheight - row - height < 100 then
                height = height + trim
            end
        else
            local positions = string.explode(bleed, ",")
            for _, v in ipairs(positions) do
                if v == "top" then
                    height = height + trim
                    shift_up = trim
                elseif v == "right" then
                    width = width + trim
                elseif v == "bottom" then
                    height = height + trim
                elseif v == "left" then
                    width = width + trim
                    shift_left = trim
                end
            end
        end
    end

    local border_width_sp = border_width and tex.sp(border_width) or nil
    local n = publisher.drawing.box(width, height, colorname, border_color, border_width_sp)
    node.set_attribute(n, publisher.att_shift_left, shift_left)
    node.set_attribute(n, publisher.att_shift_up, shift_up)
    if valign then
        publisher.attribute_helpers.setprop(n, "vertical-align", valign)
    end
    return n
end

-- Bookmark
-- --------
-- PDF bookmarks (for the PDF viewer)
---@param layoutxml table
---@param dataxml table
---@return any
function commands.bookmark(layoutxml, dataxml)
    -- For bookmarks, we need two things:
    --
    -- 1) a destination and
    -- 2) the bookmark itself that points to the destination.
    --
    -- So we can safely insert the destination in our text flow but save the
    -- destination code (a number) for later. There is a slight problem now: as
    -- the text flow is asynchronous, we evaluate the bookmark during page
    -- ship out. Then we have the correct order (hopefully)
    local title = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "select", "xpath")
    local level = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "level", "number")
    local open_p = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "open", "boolean")

    local hlist = publisher.structure_tree.mkbookmarknodes(level, open_p, title, dataxml)

    if publisher.intextblockcontext == 0 then
        publisher.page_helpers.setup_page(nil, "commands#bookmark", dataxml)
        publisher.page_helpers.output_absolute_position({ nodelist = hlist, x = 0, y = 0 })
    else
        local p = publisher.par:new(nil, "bookmark")
        p:append(hlist)
        return p
    end
end

-- Circle
-- ------
-- Draw a circle or an ellipse
---@param layoutxml table
---@param dataxml table
---@return any
function commands.circle(layoutxml, dataxml)
    local radiusx = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "radiusx", "width_sp")
    local radiusy = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "radiusy", "height_sp", radiusx)
    local framecolorname = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "framecolor", "string")
    local rulewidth_sp = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "rulewidth", "length_sp", 0)
    local colorname = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "background-color", "string")
    colorname = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "backgroundcolor", "string", colorname)

    local css_rules, css_important = publisher.css:rules()
    colorname = publisher.css.pick(css_rules, css_important, "background-color", colorname) or "black"
    framecolorname = publisher.css.pick(css_rules, css_important, "color", framecolorname) or "black"

    return publisher.drawing.circle(radiusx, radiusy, colorname, framecolorname, rulewidth_sp)
end

-- Clearpage
-- ---------
-- Finishes the current page
---@param layoutxml table
---@param dataxml table
---@return any
function commands.clearpage(layoutxml, dataxml)
    local matter = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "matter", "string")
    local pagetype = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "pagetype", "string")
    local skippagetype = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "skippagetype", "string")
    local openon = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "openon", "string")
    local force = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "force", "boolean")

    publisher.page_helpers.clearpage({
        matter = matter,
        pagetype = pagetype,
        openon = openon,
        skippagetype = skippagetype,
        force = force,
        dataxml = dataxml,
    })
end

-- Clip
-- --------------
-- Apply a clip on an object for PlaceObject.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.clip(layoutxml, dataxml)
    local clip_top_sp = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "top", "length_sp", 0)
    local clip_bottom_sp = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "bottom", "length_sp", 0)
    local clip_left_sp = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "left", "length_sp", 0)
    local clip_right_sp = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "right", "length_sp", 0)
    local clip_width_sp = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "width", "width_sp", 0)
    local clip_height_sp = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "height", "height_sp", 0)
    local method = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "method", "string", "clip")

    local tab = publisher.dispatch.dispatch(layoutxml, dataxml)
    for i = 1, #tab do
        local contents = publisher.xml_helpers.element_contents(tab[i])

        if node.is_node(contents) then
            -- This case is for <Textblock>...
            tab[i].contents = publisher.drawing.clip({
                box = contents,
                clip_top_sp = clip_top_sp,
                clip_bottom_sp = clip_bottom_sp,
                clip_left_sp = clip_left_sp,
                clip_right_sp = clip_right_sp,
                clip_width_sp = clip_width_sp,
                clip_height_sp = clip_height_sp,
                method = method,
            })
        else
            -- This case is for <Table>
            for j = 1, #contents do
                if node.is_node(contents[j]) then
                    contents[j] = publisher.drawing.clip({
                        box = contents[j],
                        clip_top_sp = clip_top_sp,
                        clip_bottom_sp = clip_bottom_sp,
                        clip_left_sp = clip_left_sp,
                        clip_right_sp = clip_right_sp,
                        clip_width_sp = clip_width_sp,
                        clip_height_sp = clip_height_sp,
                        method = method,
                    })
                end
            end
        end
    end
    return tab
end

-- Color
-- -----
-- Set the color of the enclosed text.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.color(layoutxml, dataxml)
    local colorname = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "name", "string")
    local colorindex = colors_module.get_colorindex_from_name(colorname, "black")

    local p = publisher.par:new(nil, "color")

    local prev_fgcolor = publisher.current_fgcolor
    publisher.current_fgcolor = colorindex
    local tab = publisher.dispatch.dispatch(layoutxml, dataxml)
    publisher.current_fgcolor = prev_fgcolor

    for _, j in ipairs(tab) do
        local c = publisher.xml_helpers.element_contents(j)
        p:append(c, { color = colorindex })
    end

    return p
end

-- Column
-- ------
-- Set definitions for a specific column of a table.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.column(layoutxml, dataxml)
    local ret = {}
    ret.minwidth = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "minwidth", "width_sp")
    ret.width = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "width", "string")
    ret.backgroundcolor = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "background-color", "string")
    ret.backgroundcolor =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "backgroundcolor", "string", ret.backgroundcolor)
    ret.align = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "align", "string")
    ret.valign = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "valign", "string")
    ret.padding_left = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "padding-left", "length_sp")
    ret.padding_right = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "padding-right", "length_sp")

    return ret
end

-- Columns
-- -------
-- Set the width of a table to a fixed size. Expects multiple occurrences of element
-- Column as the child elements.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.columns(layoutxml, dataxml)
    local tab = publisher.dispatch.dispatch(layoutxml, dataxml)
    return tab
end

---@param layoutxml table
---@param dataxml table
---@return any
function commands.compatibility(layoutxml, dataxml)
    local movecursoronplaceobject =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "movecursoronplaceobject", "string")
    if movecursoronplaceobject then
        main.log(
            "error",
            "The setting movecursoronplaceobject has been removed in version 6.0",
            "help",
            "remove movecursoronplaceobject from Compatibility"
        )
        exit(false)
    end
    -- spacefromfont lived here only in version 5.9.5 and moved to
    -- LoadFontfile, so the layout keeps its line breaks unless a font
    -- asks for the font's own interword space.
    local spacefromfont = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "spacefromfont", "string")
    if spacefromfont then
        main.log(
            "warn",
            "The setting spacefromfont at Compatibility has been removed and is ignored",
            "help",
            "use spacefromfont at LoadFontfile instead"
        )
    end
    -- A missing attribute must leave its flag untouched, otherwise this
    -- command would undo what the defaults attribute at Layout has set.
    local raggednaturalspaces =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "raggednaturalspaces", "boolean")
    if raggednaturalspaces ~= nil then
        publisher.compatibility.raggednaturalspaces = raggednaturalspaces
    end
end

-- CopyOf
-- ------
-- Return the contents of a variable. Warning: this function does not actually copy the contents, so the name is a bit misleading.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.copy_of(layoutxml, dataxml)
    local selection
    if layoutxml[1] and #layoutxml[1] > 0 then
        return table.concat(layoutxml)
    else
        local selectionstring = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "select", "string")
        local seq, msg = dataxml:eval(selectionstring)
        if msg then
            main.log("error", msg)
            return
        end
        selection = {}
        for _, itm in ipairs(seq) do
            selection[#selection + 1] = itm
        end
        if type(selection) == "table" and selection[1] == "expand" then
            local tmp = publisher.dispatch.dispatch(selection, dataxml)
            return tmp
        end
        return publisher.utilities.deepcopy(selection)
    end
end

-- DefineColor
-- -----------
-- Colors can be in model cmyk or rgb.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.define_color(layoutxml, dataxml)
    local name = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "name", "string")
    local value = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "value", "string")
    local alpha = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "alpha", "number")
    local saturation = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "saturation", "number", "1")
    local model = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "model", "string")
    local colorname = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "colorname", "string")
    local overprint = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "overprint", "boolean")
    local usecolorprofile =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "usecolorprofile", "boolean", true)

    local color = setmetatable({}, colors_module.colormetatable)
    color.overprint = overprint
    if alpha then
        publisher.drawing.transparentcolorstack()
        -- color.alpha is in the range of 0 to 100
        color.alpha = alpha
    end
    local op
    if overprint then
        op = "/GS0 gs"
    else
        op = ""
    end

    local mpname = function(str)
        local invalid = "[^a-z_A-Z]"
        if string.find(str, invalid) then
            local mpcolorname = string.gsub(str, invalid, "")
            publisher.metapostcolorwarnings[#publisher.metapostcolorwarnings + 1] = { str, mpcolorname }
            return mpcolorname
        end
        return str
    end

    if model == "cmyk" then
        color.c = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "c", "number")
        color.m = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "m", "number")
        color.y = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "y", "number")
        color.k = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "k", "number")
        color.pdfstring = string.format(
            "%s %g %g %g %g k %g %g %g %g K",
            op,
            color.c / 100,
            color.m / 100,
            color.y / 100,
            color.k / 100,
            color.c / 100,
            color.m / 100,
            color.y / 100,
            color.k / 100
        )
        publisher.metapostcolors[mpname(name)] =
            { model = "cmyk", c = color.c / 100, m = color.m / 100, y = color.y / 100, k = color.k / 100 }
    elseif model == "rgb" then
        color.r = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "r", "number") / 100
        color.g = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "g", "number") / 100
        color.b = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "b", "number") / 100
        color.pdfstring =
            string.format("%s %g %g %g rg %g %g %g RG", op, color.r, color.g, color.b, color.r, color.g, color.b)
        publisher.metapostcolors[mpname(name)] = { model = "rgb", r = color.r, g = color.g, b = color.b }
    elseif model == "RGB" then
        color.r = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "r", "number") / 255
        color.g = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "g", "number") / 255
        color.b = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "b", "number") / 255
        color.pdfstring =
            string.format("%s %g %g %g rg %g %g %g RG", op, color.r, color.g, color.b, color.r, color.g, color.b)
        publisher.metapostcolors[mpname(name)] = { model = "rgb", r = color.r, g = color.g, b = color.b }
    elseif model == "gray" then
        color.g = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "g", "number")
        color.pdfstring = string.format("%s %g g %g G", op, color.g / 100, color.g / 100)
        publisher.metapostcolors[mpname(name)] = { model = "gray", g = color.g / 100 }
    elseif model == "spotcolor" then
        if not publisher.pro then
            main.log("error", "spot colors need a Pro plan")
            publisher.has_pro_error = true
            return
        end
        local c = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "c", "number")
        local m = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "m", "number")
        local y = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "y", "number")
        local k = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "k", "number")
        color.colornum = spotcolors.register(colorname, c, m, y, k, usecolorprofile)
        color.saturation = saturation
    elseif value then
        local calpha
        color.r, color.g, color.b, calpha = colors_module.getrgb(value)
        if calpha then
            color.alpha = calpha
        end
        color.pdfstring =
            string.format("%s %g %g %g rg %g %g %g RG", op, color.r, color.g, color.b, color.r, color.g, color.b)
        model = "rgb"
        publisher.metapostcolors[mpname(name)] = { model = model, r = color.r, g = color.g, b = color.b }
    else
        main.log("error", string.format("Unknown color model: %s", model or "?"))
    end

    color.model = model
    color.index = colors_module.register_color(name)
    main.log("info", "Define color", "name", name, "index", color.index)
    colors_module.colors[name] = color
end

-- DefineColorprofile
-- -----------
-- Associate a name with a color profile.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.define_colorprofile(layoutxml, dataxml)
    local condition = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "condition", "string", "None")
    local colors = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "colors", "number", 4)
    local filename = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "filename", "string")
    local identifier =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "identifier", "string", "identifier")
    local info = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "info", "string", "info")
    local name = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "name", "string", "default")
    local registry =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "registry", "string", "http://www.color.org")
    spotcolors.register_colorprofile(name, {
        filename = filename,
        identifier = identifier,
        condition = condition,
        registry = registry,
        colors = colors,
        info = info,
    })
end

-- DefineGraphic
-- ------------
-- Define a metapost graphic for later use
---@param layoutxml table
---@param dataxml table
---@return any
function commands.define_graphic(layoutxml, dataxml)
    local name = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "name", "string")
    local code
    code = publisher.xpath.string_value(layoutxml)
    publisher.metapostgraphics[name] = code
end

-- Define Textformat
-- ----------------
-- A text format defines the alignment and indentation of a paragraph.
--
-- The rules for textformat:
--
-- * if a paragraph has a textformat then use it, end
-- * if the textblock has a textformat then use it, end
-- * use the textformat `text` end
---@param layoutxml table
---@param dataxml table
---@return any
function commands.define_textformat(layoutxml, dataxml)
    local alignment = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "alignment", "string")
    local borderbottom = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "border-bottom", "string")
    local bordertop = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "border-top", "string")
    local breakbefore = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "break-before", "string")
    local breakbelow = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "break-below", "boolean", true)
    local colpaddingtop =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "column-padding-top", "length_sp")
    local filllastline = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "fill-last-line", "number")
    local htmlverticalspacing =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "html-vertical-spacing", "string")
    local hyphenate = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "hyphenate", "boolean", true)
    local hyphenchar = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "hyphenchar", "string")
    local indentation = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "indentation", "length")
    local letterspacing = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "letter-spacing", "string")
    local marginbottom = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "margin-bottom", "string")
    local margintop = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "margin-top", "string")
    local margintopboxstart =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "margin-top-box-start", "length_sp")
    local name = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "name", "string")
    local orphan = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "orphan", "booleanornumber", false)
    local cssfontsize = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "cssfontsize", "boolean", false)
    local paddingbottom = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "padding-bottom", "string")
    local paddingtop = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "padding-top", "string")
    local rows = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "rows", "number")
    local tab = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "tab", "string")
    local tabstops = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "tab-stops", "string")
    local widow = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "widow", "booleanornumber", false)
    local fmt = {
        colpaddingtop = colpaddingtop,
        htmlverticalspacing = htmlverticalspacing,
        name = name,
        cssfontsize = cssfontsize,
    }

    if breakbefore == "page" then
        fmt.break_before = "page"
    end

    if
        alignment == "leftaligned"
        or alignment == "rightaligned"
        or alignment == "centered"
        or alignment == "start"
        or alignment == "end"
    then
        fmt.alignment = alignment
    else
        fmt.alignment = "justified"
    end
    if orphan == false then
        fmt.orphan = 2
    elseif tonumber(orphan) then
        fmt.orphan = tonumber(orphan)
    else
        fmt.orphan = 0
    end

    if widow == false then
        fmt.widow = 2
    elseif tonumber(widow) then
        fmt.widow = tonumber(widow)
    else
        fmt.widow = 0
    end

    fmt.disable_hyphenation = not hyphenate
    fmt.hyphenchar = hyphenchar
    -- letter-spacing: a plain number is 1/1000 em (font size dependent,
    -- converted in mknodes()), a length is an absolute value in sp.
    if letterspacing then
        local num = tonumber(letterspacing)
        if num then
            fmt.letterspacing_em = num
        else
            fmt.letterspacing = tex.sp(letterspacing)
        end
    end

    if indentation then
        fmt.indent = tex.sp(indentation)
    end
    if rows then
        fmt.rows = rows
    else
        fmt.rows = 1
    end
    if bordertop then
        fmt.bordertop = tex.sp(bordertop)
    end
    if borderbottom then
        fmt.borderbottom = tex.sp(borderbottom)
    end
    if margintop then
        fmt.margintop = tex.sp(margintop)
    end
    if marginbottom then
        fmt.marginbottom = tex.sp(marginbottom)
    end
    if paddingtop then
        fmt.paddingtop = tex.sp(paddingtop)
    end
    if paddingbottom then
        fmt.paddingbottom = tex.sp(paddingbottom)
    end

    fmt.breakbelow = breakbelow
    if margintopboxstart then
        fmt.margintopboxstart = margintopboxstart
    else
        fmt.margintopboxstart = fmt.margintop
    end

    fmt.tab = tab
    if tabstops then
        fmt.tabstops = publisher.tabstops.parse(tabstops)
    end

    if filllastline then
        fmt.filllastline = filllastline
    end

    publisher.textformats[name] = fmt
end

-- Define FontAlias
-- -----------------
-- Define a font alias.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.define_fontalias(layoutxml, dataxml)
    local existing = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "existing", "string")
    local alias = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "alias", "string")
    publisher.fontaliases[alias] = existing
end

-- Define Fontfamily
-- -----------------
-- Define a font family. A font family must consist of a `Regular` shape, optional are `Bold`,
-- `BoldItalic` and `Italic`.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.define_fontfamily(layoutxml, dataxml)
    -- fontsize and baselineskip are in dtp points (bp, 1 bp ≈ 65782 sp)
    -- Concrete font instances are created here. fontsize and baselineskip are known
    local name = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "name", "string")
    local size = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "fontsize", "string")
    local scriptsize = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "scriptsize", "length_sp")
    local supershift = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "supershift", "length_sp")
    local subshift = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "subshift", "length_sp")
    local baselineskip = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "leading", "string")
    if size == nil then
        main.log("error", "DefineFontfamily: no size given.")
        return
    end

    -- warning: this is not the same! See bug #99.
    if tonumber(size) == nil then
        size = tex.sp(size)
    else
        size = tex.sp(tostring(size) .. "pt")
    end
    if size == nil then
        main.log("error", "DefineFontfamily: could not parse the fontsize.")
        return
    end

    if baselineskip == nil then
        main.log("error", "DefineFontfamily: no leading given.")
        return
    end
    if tonumber(baselineskip) == nil then
        baselineskip = tex.sp(baselineskip)
    else
        baselineskip = tex.sp(tostring(baselineskip) .. "pt")
    end
    if baselineskip == nil then
        main.log("error", "DefineFontfamily: could not parse the leading.")
        return
    end

    local elementname, fontface
    local regular, bold, italic, bolditalic
    for _, v in ipairs(layoutxml) do
        elementname = v[".__local_name"]
        fontface = publisher.attribute_helpers.read_attribute(v, dataxml, "fontface", "string")
        fontface = publisher.fontfamilies.get_fontname(fontface)
        if type(v) ~= "table" then
            -- ignore
        elseif elementname == "Regular" then
            regular = fontface
        elseif elementname == "Bold" then
            bold = fontface
        elseif elementname == "Italic" then
            italic = fontface
        elseif elementname == "BoldItalic" then
            bolditalic = fontface
        end
    end
    publisher.fontfamilies.define_fontfamily(
        regular,
        bold,
        italic,
        bolditalic,
        name,
        size,
        baselineskip,
        scriptsize,
        supershift,
        subshift
    )
end

-- DefineMatter
---@param layoutxml table
---@param dataxml table
---@return any
function commands.definematter(layoutxml, dataxml)
    local name = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "name", "string")
    local label = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "label", "string")
    local prefix = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "prefix", "string")
    local resetafter = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "resetafter", "boolean")
    local resetbefore = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "resetbefore", "boolean")
    publisher.matters[name] = { label = label, prefix = prefix, resetafter = resetafter, resetbefore = resetbefore }
end

-- Element
-- -------
-- Create an element for use with Attribute and SaveDataset
---@param layoutxml table
---@param dataxml table
---@return any
function commands.element(layoutxml, dataxml)
    local name = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "name", "string")
    local ret = {
        [".__local_name"] = name,
        [".__name"] = name,
        [".__attributes"] = {},
        [".__namespace"] = "",
        [".__ns"] = {},
        [".__type"] = "element",
    }

    local tab = publisher.dispatch.dispatch(layoutxml, dataxml)
    for _, v in ipairs(tab) do
        local contents = publisher.xml_helpers.element_contents(v)
        if contents then
            local eltname = publisher.xml_helpers.elementname(v)
            if contents[".__type"] == "attribute" then
                -- Attribute
                for _k, _v in pairs(contents) do
                    if _k ~= ".__type" then
                        ret[_k] = _v
                        ret[".__attributes"][_k] = _v
                    end
                end
            elseif eltname == "Value" then
                ret[#ret + 1] = contents
            else
                -- .__local_name can be nil if we add Elements in another Element
                -- The Elements are stored in sub-tables
                if contents[".__local_name"] == nil then
                    for i = 1, #contents do
                        ret[#ret + 1] = contents[i]
                    end
                else
                    ret[#ret + 1] = contents
                end
            end
        end
    end
    return ret
end

-- FontFace
-- --------
-- Set the font face (family) of the enclosed text.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.fontface(layoutxml, dataxml)
    local fontfamily = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "fontfamily", "string")
    local familynumber = publisher.fonts.lookup_fontfamily_name_number[fontfamily]
    if not familynumber then
        main.log("error", string.format("font: family %q unknown", fontfamily))
    else
        local p = publisher.par:new(nil, "fontface")
        local tab = publisher.dispatch.dispatch(layoutxml, dataxml)
        for _, j in ipairs(tab) do
            local c = publisher.xml_helpers.element_contents(j)
            p:append(c, { fontfamily = familynumber })
        end

        return p
    end
end

-- ForAll
-- --------
-- Execute the child elements for all elements given by the `select` attribute.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.forall(layoutxml, dataxml)
    local limit = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "limit", "number")
    local start = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "start", "number")

    local tab = {}
    if limit or start then
        main.log("error", "ForAll: the new xpath parser does not allow limit or start, please use predicates instead.")
    end
    local selection = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "select", "xpathraw")
    if not selection then
        return tab
    end
    for i = 1, #selection do
        local iterdata = {}
        for k, v in pairs(dataxml) do
            iterdata[k] = v
        end
        setmetatable(iterdata, getmetatable(dataxml))
        iterdata.pos = i
        iterdata.sequence = { selection[i] }
        iterdata.size = #selection
        local tmp_tab = publisher.dispatch.dispatch(layoutxml, iterdata)
        for j = 1, #tmp_tab do
            tab[#tab + 1] = tmp_tab[j]
        end
    end
    return tab
end

-- Frame
-- --------------
-- Apply a frame on an object for PlaceObject. Frames can be nested (with Transformation)
---@param layoutxml table
---@param dataxml table
---@return any
function commands.frame(layoutxml, dataxml)
    local tab = publisher.dispatch.dispatch(layoutxml, dataxml)
    local b_radius = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "border-radius", "string")
    local b_b_r_radius =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "border-bottom-right-radius", "string")
    local b_t_r_radius =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "border-top-right-radius", "string")
    local b_t_l_radius =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "border-top-left-radius", "string")
    local b_b_l_radius =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "border-bottom-left-radius", "string")
    local framecolor = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "framecolor", "string")
    local backgroundcolor = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "background-color", "string")
    backgroundcolor =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "backgroundcolor", "string", backgroundcolor)
    local rulewidth_sp = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "rulewidth", "length_sp", 26312) -- 0.4bp
    local clip = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "clip", "boolean", true)

    local css_rules, css_important = publisher.css:rules()

    b_b_r_radius = publisher.css.pick(css_rules, css_important, "border-bottom-right-radius", b_b_r_radius or b_radius)
    b_b_l_radius = publisher.css.pick(css_rules, css_important, "border-bottom-left-radius", b_b_l_radius or b_radius)
    b_t_r_radius = publisher.css.pick(css_rules, css_important, "border-top-right-radius", b_t_r_radius or b_radius)
    b_t_l_radius = publisher.css.pick(css_rules, css_important, "border-top-left-radius", b_t_l_radius or b_radius)

    for i = 1, #tab do
        local contents = publisher.xml_helpers.element_contents(tab[i])
        if node.is_node(contents) then
            -- This case is for <Textblock>...
            if backgroundcolor then
                contents = publisher.drawing.background(contents, backgroundcolor)
            end
            tab[i].contents = publisher.drawing.frame({
                box = contents,
                clip = clip,
                colorname = framecolor,
                rulewidth = rulewidth_sp,
                b_b_r_radius = tex.sp(b_b_r_radius or 0),
                b_t_r_radius = tex.sp(b_t_r_radius or 0),
                b_t_l_radius = tex.sp(b_t_l_radius or 0),
                b_b_l_radius = tex.sp(b_b_l_radius or 0),
            })
        else
            -- This case is for <Table>
            for j = 1, #contents do
                if node.is_node(contents[j]) then
                    if backgroundcolor then
                        contents[j] = publisher.drawing.background(contents[j], backgroundcolor)
                    end
                    contents[j] = publisher.drawing.frame({
                        box = contents[j],
                        clip = clip,
                        colorname = framecolor,
                        rulewidth = rulewidth_sp,
                        b_b_r_radius = tex.sp(b_b_r_radius or 0),
                        b_t_r_radius = tex.sp(b_t_r_radius or 0),
                        b_t_l_radius = tex.sp(b_t_l_radius or 0),
                        b_b_l_radius = tex.sp(b_b_l_radius or 0),
                    })
                end
            end
        end
    end
    return tab
end

-- Function
-- -----
--
---@param layoutxml table
---@param dataxml table
---@return any
function commands.func(layoutxml, dataxml)
    local name = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "name", "string")
    local params = {}

    local exploded = string.explode(name, ":")
    if #exploded ~= 2 then
        main.log("error", "function name needs a prefix and a name")
    end
    local prefix, functionname
    prefix = exploded[1]
    functionname = exploded[2]
    local ns = dataxml.namespaces[prefix]
    if not ns then
        main.log("error", string.format("No namespace defined for prefix %q", prefix))
        return
    end

    for i = 1, #layoutxml do
        local thisitem = layoutxml[i]
        if publisher.xpath.is_element(thisitem) and thisitem[".__local_name"] == "Param" then
            local attr = thisitem[".__attributes"]
            params[#params + 1] = attr.name
        end
    end

    local fn = function(fndataxml, arg)
        local copy = fndataxml:copy()
        for i = 1, #arg do
            copy.vars[params[i]] = arg[i]
        end

        local x = publisher.dispatch.dispatch(layoutxml, copy)
        local res = {}
        local has_value = false
        for i = 1, #x do
            local thiselt = x[i]
            local eltname = publisher.xml_helpers.elementname(thiselt)
            if eltname == "Value" then
                -- A raw contents table comes from a nested function call
                -- that returned dispatch entries (table rows etc.). Those
                -- entries are already spliced into x by dispatch, so the
                -- Value entry is redundant and must not switch this
                -- function into value mode.
                local contents = publisher.xml_helpers.element_contents(thiselt)
                if not (type(contents) == "table" and contents.raw == true) then
                    res[#res + 1] = thiselt
                    has_value = true
                end
            elseif eltname ~= "Param" then
                res[#res + 1] = thiselt
            end
        end
        local ret
        if has_value then
            -- Unwrap the dispatch entries so the function returns a plain
            -- XPath sequence, just like the inline expression would. See #704.
            ret = {}
            for i = 1, #res do
                local tmp = res[i]
                if type(tmp) == "table" and tmp["elementname"] == "Value" then
                    local contents = publisher.xml_helpers.element_contents(tmp)
                    if type(contents) == "table" and not contents[".__type"] then
                        for j = 1, #contents do
                            ret[#ret + 1] = contents[j]
                        end
                    elseif contents ~= nil then
                        ret[#ret + 1] = contents
                    end
                end
            end
        else
            ret = res
        end
        -- ret.raw is used in <Value>
        ret.raw = not has_value
        return ret, nil
    end
    -- name, namespace, function, minarg, maxarg
    publisher.xpath.registerFunction({ functionname, ns, fn, #params, #params })
end

-- Param
-- -----
--
---@param layoutxml table
---@param dataxml table
---@return any
function commands.param(layoutxml, dataxml)
    local name = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "name", "string")
    return name
end
-- Grid
-- -----
-- Set the grid in a group (also in a pagetype?)
---@param layoutxml table
---@param dataxml table
---@return any
function commands.grid(layoutxml, dataxml)
    local width = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "width", "length_sp")
    local height = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "height", "length_sp") -- shouldn't this be height_sp??? --PG
    local nx = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "nx", "string")
    local ny = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "ny", "string")
    local dx = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "dx", "length_sp")
    local dy = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "dy", "length_sp")

    -- layoutxml and dataxml are used when determining the grid of a pagetype
    return {
        width = width,
        height = height,
        nx = tonumber(nx),
        ny = tonumber(ny),
        dx = dx,
        dy = dy,
        layoutxml = layoutxml,
        dataxml = dataxml,
    }
end

-- Group
-- -----
-- Create a virtual area
---@param layoutxml table
---@param dataxml table
---@return any
function commands.group(layoutxml, dataxml)
    local elementname
    local grid
    publisher.page_helpers.setup_page(nil, "commands#group", dataxml)
    local groupname = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "name", "string")

    if publisher.groups[groupname] == nil then
        main.log("debug", "Create group", "name", groupname)
    else
        main.log("debug", "Re-use group", "name", groupname)
        -- The old nodes are still in the group. We should clean the nodes
        -- but this cleans too much.
        node.flush_list(publisher.groups[groupname].contents)
        publisher.groups[groupname] = nil
    end

    for _, v in ipairs(layoutxml) do
        elementname = v[".__local_name"]
        if type(v) == "table" and elementname == "Grid" then
            grid = commands.grid(v, dataxml)
        end
    end

    local r = grid_module.new(grid_module, -999)
    r:set_margin(0, 0, 0, 0)
    if grid then
        if grid.nx or grid.ny then
            main.log("error", "Setting grid via nx or ny doesn't make sense in groups. Fallback to 1cm.")
            grid.width = tex.sp("1cm")
            grid.height = grid.width
        end
        r:set_width_height({ wd = grid.width, ht = grid.height })
    else
        r:set_width_height({
            wd = publisher.current_page.grid.gridwidth,
            ht = publisher.current_page.grid.gridheight,
            dx = publisher.current_page.grid.grid_dx,
        })
    end
    publisher.groups[groupname] = {
        contents = nil,
        grid = r,
    }

    local save_grid = publisher.current_grid
    local save_groupname = publisher.current_group

    publisher.current_group = groupname
    publisher.current_grid = r

    for _, v in ipairs(layoutxml) do
        elementname = v[".__local_name"]
        if type(v) == "table" and elementname == "Contents" then
            publisher.dispatch.dispatch(v, dataxml)
        end
    end

    publisher.current_group = save_groupname
    publisher.current_grid = save_grid
end

-- Groupcontents
-- -----
-- Insert the contents of a virtual area into a table cell.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.groupcontents(layoutxml, dataxml)
    local name = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "name", "string")
    local g = publisher.groups[name]
    if not g then
        main.log("error", string.format("group %q does not exist!", tostring(name)))
        return { publisher.page_helpers.emergency_block() }
    end
    return { node.copy(g.contents) }
end

-- HTML
-- ------
-- Collect paragraphs to insert into the text stream (Textblock/Text).
-- When used directly in Output, implements pull-interface with incremental element parsing
-- to ensure correct position tracking for tables.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.html(layoutxml, dataxml)
    local selection = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "select", "xpathraw")
    local expand_text = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "expand-text", "string", "no")
    local csstext = publisher.css:gettext()
    local varchain = publisher.css:varchain()
    local tab

    -- Check if selection is already an XML structure (e.g., from sd:decode-html)
    -- decode-html returns an XML structure with .__local_name, .__type etc.
    local function get_local_name(t)
        if type(t) ~= "table" then
            return nil
        end
        return t[".__local_name"] or t["local"] or t.elementname
    end

    -- Expand XPath expressions in curly braces: {expr} -> evaluated value
    local function expand_xpath(text)
        if expand_text ~= "yes" then
            return text
        end
        -- Match {expr} but not {{ (escaped braces)
        local result = string.gsub(text, "%{%{", "\0DOUBLE_OPEN\0")
        result = string.gsub(result, "%}%}", "\0DOUBLE_CLOSE\0")
        result = string.gsub(result, "%{([^}]+)%}", function(expr)
            local val
            local seq, msg = dataxml:eval(expr)
            if msg then
                splib.log("warn", "XPath evaluation failed", "expression", expr, "message", msg)
                return "{" .. expr .. "}"
            end
            val = publisher.xpath.string_value(seq)
            -- Escape HTML entities in the result
            val = string.gsub(val, "&", "&amp;")
            val = string.gsub(val, "<", "&lt;")
            val = string.gsub(val, ">", "&gt;")
            return val
        end)
        result = string.gsub(result, "\0DOUBLE_OPEN\0", "{")
        result = string.gsub(result, "\0DOUBLE_CLOSE\0", "}")
        return result
    end

    -- Convert XML structure to HTML string
    local function xml_to_html(node)
        if type(node) ~= "table" then
            -- Text node - escape HTML entities
            local s = tostring(node)
            s = expand_xpath(s) -- Expand before escaping (expand_xpath does its own escaping)
            if expand_text ~= "yes" then
                s = string.gsub(s, "&", "&amp;")
                s = string.gsub(s, "<", "&lt;")
                s = string.gsub(s, ">", "&gt;")
            end
            return s
        end
        local name = node[".__local_name"]
        if not name then
            return ""
        end

        local html = "<" .. name
        -- Add attributes if present
        if node[".__attributes"] then
            for k, v in pairs(node[".__attributes"]) do
                local attr_val = expand_xpath(tostring(v))
                html = html .. " " .. k .. '="' .. attr_val .. '"'
            end
        end
        html = html .. ">"

        -- Add children
        for i = 1, #node do
            html = html .. xml_to_html(node[i])
        end

        html = html .. "</" .. name .. ">"
        return html
    end

    -- No select attribute: use inline children of <HTML> element
    if selection == nil then
        local htmltext = ""
        for i = 1, #layoutxml do
            htmltext = htmltext .. xml_to_html(layoutxml[i])
        end
        tab = splib.parse_raw_html_text(htmltext, csstext, varchain)
    elseif type(selection) == "table" and selection[1] and type(selection[1]) == "table" then
        local inner = selection[1]
        local inner_name = get_local_name(inner)

        if inner_name == "dummy" then
            -- decode-html result: children of dummy are the HTML elements
            local htmltext = ""
            for i = 1, #inner do
                htmltext = htmltext .. xml_to_html(inner[i])
            end
            tab = splib.parse_raw_html_text(htmltext, csstext, varchain)
        elseif inner[".__local_name"] then
            -- Check if children are XML elements or just text (CDATA)
            local has_element_children = false
            for i = 1, #inner do
                if type(inner[i]) == "table" and inner[i][".__local_name"] then
                    has_element_children = true
                    break
                end
            end

            if has_element_children then
                -- XML element with element children (e.g., <kursiv><i>text</i></kursiv>)
                -- Convert children to HTML string
                local htmltext = ""
                for i = 1, #inner do
                    htmltext = htmltext .. xml_to_html(inner[i])
                end
                tab = splib.parse_raw_html_text(htmltext, csstext, varchain)
            else
                -- XML element with only text children (CDATA) - use string_value
                local htmltext = publisher.xpath.string_value(selection)
                tab = splib.parse_raw_html_text(htmltext, csstext, varchain)
            end
        else
            -- Unknown structure, try string conversion
            local htmltext = publisher.xpath.string_value(selection)
            tab = splib.parse_raw_html_text(htmltext, csstext, varchain)
        end
    else
        -- Normal path: selection is a string or can be converted to one
        local htmltext = publisher.xpath.string_value(selection)
        -- Parse the raw HTML structure (but don't build nodes yet - lazy parsing)
        tab = splib.parse_raw_html_text(htmltext, csstext, varchain)
    end
    if tab == nil then
        main.log("error", "HTML: could not parse the HTML text", lineinfo(layoutxml))
        return nil
    end

    -- Create a lazy proxy object that only parses when accessed
    -- This avoids early parsing which would create pages before pull() is called
    local ret = {}
    local parsed_blocks = nil

    -- Helper function to parse on demand (for non-pull contexts like Textblock/Text)
    local function ensure_parsed()
        if parsed_blocks == nil then
            parsed_blocks = publisher.nodes.parse_html(tab, {}, dataxml)
            parsed_blocks = publisher.flatten_boxes(parsed_blocks)
        end
        return parsed_blocks
    end

    -- Metatable for lazy access to parsed blocks
    setmetatable(ret, {
        __index = function(t, k)
            if type(k) == "number" then
                local blocks = ensure_parsed()
                return blocks[k]
            end
            return rawget(t, k)
        end,
        __len = function(_t)
            local blocks = ensure_parsed()
            return #blocks
        end,
        __ipairs = function(_t)
            local blocks = ensure_parsed()
            return ipairs(blocks)
        end,
        __pairs = function(_t)
            local blocks = ensure_parsed()
            return pairs(blocks)
        end,
    })

    -- Height of an object up to its first possible break: the least that
    -- has to fit together with the elements before it that have
    -- break-after: avoid. The rest of a vertical list can be split off to
    -- the next page later (see vsplit). vsplit does not break below an
    -- entry marked break_below_forbidden (for example the first line of a
    -- paragraph because of orphans, or the markers for the borders of a
    -- box), so these entries count together with the next one. Entries
    -- without height are no useful break. Other objects count with their
    -- full height.
    local function height_to_first_break(obj)
        if obj.id ~= publisher.vlist_node then
            return obj.height + obj.depth
        end
        local h = 0
        local n = obj.list
        while n do
            local id = n.id
            if id == publisher.glue_node then
                h = h + n.width
            elseif id == publisher.kern_node then
                h = h + n.kern
            elseif id == publisher.hlist_node or id == publisher.vlist_node or id == publisher.rule_node then
                local nh = n.height + n.depth
                h = h + nh
                if nh > 0 and n.next and not node.has_attribute(n, publisher.att_break_below_forbidden) then
                    return h
                end
            end
            n = n.next
        end
        return obj.height + obj.depth
    end

    -- Direct output method for HTML - outputs elements one at a time at absolute positions
    -- Key improvement: each element is parsed individually, so tables get the correct
    -- available height at parse time (not a pre-computed value)
    -- Elements are parsed only once and their output blocks are cached for multi-page handling
    ret.output_direct = function(parameters, dxml)
        local cg = parameters.current_grid
        local areaname = parameters.area or publisher.default_areaname
        local maxwidth = parameters.width

        -- Initialize state on first call
        if not ret._initialized then
            ret._initialized = true
            ret._element_index = 1
            ret._block_index = 1
            ret._prev_margin_bottom = 0
            ret._fontfamilies = tab.fontfamilies
            ret._parsed_elements = {} -- Cache for parsed elements
            ret._pending_output = nil -- Buffer for elements with break-after: avoid

            -- Normalize tree once (required for proper element structure)
            local tree_mod = require("html.tree")
            tree_mod.normalize_html_tree(tab[1])

            -- Extract top-level elements from body
            ret._elements = {}
            local root = tab[1]
            ret._body = nil
            for i = 1, #root do
                if type(root[i]) == "table" and root[i].elementname == "body" then
                    ret._body = root[i]
                    break
                end
            end
            local container = ret._body or root
            for i = 1, #container do
                local elt = container[i]
                -- Text and inline elements directly below body have been
                -- grouped by normalize_html_tree() and have no element name.
                local is_block = type(elt) == "table" and elt.elementname
                local is_inline = type(elt) == "table" and elt.mode == "horizontal"
                if is_block or (is_inline and tree_mod.has_inline_content(elt)) then
                    ret._elements[#ret._elements + 1] = elt
                end
            end
        end

        local elements = ret._elements
        local current_y_sp = parameters.start_y_sp
        -- margins don't collapse with the bottom margin of the previous page
        if not parameters.page_has_content then
            ret._prev_margin_bottom = 0
        end
        -- this page starts after an automatic page break
        local continued = ret._started and not parameters.page_has_content
        ret._started = true
        local margin_top = cg.margin_top or 0
        local margin_left = cg.margin_left or 0
        local extra_margin = cg.extra_margin or 0
        local fn = cg:framenumber(areaname)
        local thisframe = cg.positioning_frames[areaname][fn]

        local offset_x = margin_left + extra_margin + (thisframe.column - 1) * cg.gridwidth
        local offset_y = (thisframe.row - 1) * cg.gridheight

        -- Save original getheight
        local original_getheight = publisher.page_helpers.getheight

        while ret._element_index <= #elements do
            -- Check if this element was already parsed
            if not ret._parsed_elements[ret._element_index] then
                local elt = elements[ret._element_index]
                local is_table = (elt.elementname == "table")

                -- Calculate remaining height on current page
                local remaining_height = parameters.page_height_sp - current_y_sp

                -- For tables: override getheight to return correct remaining height
                if is_table then
                    local current_remaining = remaining_height
                    local page_content_height = parameters.page_height_sp - margin_top
                    publisher.page_helpers.getheight = function(relative_framenumber, _dxml)
                        if relative_framenumber == 1 then
                            return current_remaining
                        else
                            -- Subsequent pages: full content height
                            return page_content_height
                        end
                    end
                end

                -- Create a temporary tree with just this element for parsing
                -- Use body's styles (not html's) for proper CSS inheritance
                local body_styles = ret._body and ret._body.styles or tab[1].styles
                local temp_body = {
                    elementname = "body",
                    styles = body_styles,
                    attributes = ret._body and ret._body.attributes or {},
                    [1] = elt,
                }
                local temp_html = {
                    elementname = "html",
                    styles = tab[1].styles,
                    attributes = tab[1].attributes or {},
                    [1] = temp_body,
                }
                local temp_tree = {
                    typ = "csshtmltree",
                    fontfamilies = ret._fontfamilies,
                    [1] = temp_html,
                }

                -- Set calculated_width for this element
                temp_html.styles.calculated_width = dxml.vars["__maxwidth"] or maxwidth

                -- Parse this single element (only once!)
                local parsed = publisher.nodes.parse_html(temp_tree, {}, dxml)
                parsed = publisher.flatten_boxes(parsed)

                -- Restore original getheight
                publisher.page_helpers.getheight = original_getheight

                -- Format all blocks immediately (they can only be formatted once!)
                local formatted_objects = {}
                for bi = 1, #parsed do
                    local block = parsed[bi]
                    local obj = block:format(maxwidth, parameters, dxml)
                    if obj then
                        formatted_objects[#formatted_objects + 1] = {
                            obj = obj,
                            -- Note: flatten_boxes uses margin_top/margin_bottom (with underscore)
                            margintop = block.margin_top or block.margintop or 0,
                            marginbottom = block.margin_bottom or block.marginbottom or 0,
                            break_before = block.break_before,
                            break_after = block.break_after,
                        }
                    end
                end

                -- Cache the formatted objects for this element
                ret._parsed_elements[ret._element_index] = {
                    objects = formatted_objects,
                    obj_index = 1,
                }

                -- Check if this element has break-after: avoid
                -- Look at the last object to determine this
                if #formatted_objects > 0 then
                    local last_obj = formatted_objects[#formatted_objects]
                    if last_obj.break_after == "avoid" then
                        ret._parsed_elements[ret._element_index].has_break_after_avoid = true
                    end
                end
            end

            -- Get cached formatted objects
            local elem_state = ret._parsed_elements[ret._element_index]
            local objects = elem_state.objects

            -- If this element has break-after: avoid and we're just starting to process it,
            -- store all objects in pending buffer instead of outputting them.
            -- Consecutive elements with break-after: avoid (for example a
            -- date line and a heading) form a chain: they are added to the
            -- pending buffer, so the whole chain moves to the next page
            -- together with the first line of the following element. The
            -- cached object lists are copied, not modified.
            if elem_state.has_break_after_avoid and elem_state.obj_index == 1 then
                local pending = {}
                for pi = 1, #(ret._pending_output or {}) do
                    pending[#pending + 1] = ret._pending_output[pi]
                end
                for oi = 1, #objects do
                    pending[#pending + 1] = objects[oi]
                end
                ret._pending_output = pending
                -- Mark all objects as processed
                elem_state.obj_index = #objects + 1
                -- Move to next element
                ret._element_index = ret._element_index + 1
                -- Continue with next element (which will check pending)
                goto continue_outer_loop
            end

            -- Check if there's pending output from previous element with break-after: avoid
            -- We need to check BEFORE processing this element's objects
            if ret._pending_output and elem_state.obj_index == 1 and #objects > 0 then
                -- Calculate height of first object of current element. Only
                -- its part up to the first possible break has to fit, the
                -- rest may move on.
                local first_item = objects[1]
                local first_obj = first_item.obj
                local first_height = height_to_first_break(first_obj)
                local first_margin_top = first_item.margintop

                -- Calculate total height of pending objects
                local pending_height = 0
                local pending_margin_bottom = 0
                for pi = 1, #ret._pending_output do
                    local pitem = ret._pending_output[pi]
                    local pobj = pitem.obj
                    pending_height = pending_height + pobj.height + pobj.depth
                    pending_margin_bottom = pitem.marginbottom
                end

                -- Margin collapse between pending and first item
                local margin_overlap_pending = math.min(pending_margin_bottom, first_margin_top)
                local combined_height = pending_height + first_height - margin_overlap_pending

                -- Calculate actual starting position with margin collapse from what's already on page
                local pending_margin_top = ret._pending_output[1] and ret._pending_output[1].margintop or 0
                local margin_overlap_prev = math.min(ret._prev_margin_bottom, pending_margin_top)
                if continued and not parameters.page_has_content then
                    margin_overlap_prev = pending_margin_top
                end
                local actual_y = current_y_sp - margin_overlap_prev
                local remaining_height = parameters.page_height_sp - actual_y

                -- If combined doesn't fit and page has content, break to new page
                if combined_height > remaining_height and parameters.page_has_content then
                    -- Don't output pending yet - return for new page
                    return {
                        need_new_page = true,
                        continue_y_sp = margin_top + extra_margin,
                    }
                end

                -- Output pending objects now (they will fit with the first object of current element)
                local x_sp = 0
                for pi = 1, #ret._pending_output do
                    local pitem = ret._pending_output[pi]
                    local pobj = pitem.obj
                    local pheight = pobj.height + pobj.depth
                    local pmargin_top = pitem.margintop
                    local pmargin_bottom = pitem.marginbottom

                    local margin_overlap = math.min(ret._prev_margin_bottom, pmargin_top)
                    if continued and not parameters.page_has_content then
                        margin_overlap = pmargin_top
                    end
                    local pactual_y = current_y_sp - margin_overlap

                    publisher.page_helpers.output_absolute_position({
                        nodelist = pobj,
                        x = x_sp + offset_x,
                        y = pactual_y + offset_y,
                        allocate = (parameters.allocate ~= "no"),
                        grid = cg,
                    })

                    current_y_sp = pactual_y + pheight
                    ret._prev_margin_bottom = pmargin_bottom
                    parameters.page_has_content = true
                end

                -- Clear pending
                ret._pending_output = nil
            end

            -- Process formatted objects for this element (may span multiple pages)
            while elem_state.obj_index <= #objects do
                local item = objects[elem_state.obj_index]
                local obj = item.obj

                local obj_height = obj.height + obj.depth
                local margin_top_block = item.margintop
                local margin_bottom_block = item.marginbottom

                -- Margin collapse: margins are already built into the objects as glue
                -- For proper collapse, we need to subtract the smaller margin (the overlap)
                -- Example: h1 has margin-bottom: 20pt (built in), p has margin-top: 20pt (built in)
                -- Without correction: 20pt + 20pt = 40pt gap
                -- With collapse: should be max(20pt, 20pt) = 20pt gap
                -- So we subtract min(20pt, 20pt) = 20pt to get the correct gap
                local margin_overlap = math.min(ret._prev_margin_bottom, margin_top_block)
                -- The top margin is truncated after an automatic page break
                -- but kept after a forced one (CSS fragmentation).
                if continued and not parameters.page_has_content and not item.break_before_done then
                    margin_overlap = margin_top_block
                end

                -- Calculate actual Y position with margin collapse correction
                local actual_y = current_y_sp - margin_overlap

                -- Check for page break conditions
                local break_before = publisher.attribute_helpers.getprop(obj, "break_before") or item.break_before
                local remaining_height = parameters.page_height_sp - actual_y

                -- Handle break-before: page/always
                -- - "page": force a page break, but not if already at page start
                -- - "always": always force a page break (may create empty page)
                -- Use a flag to prevent infinite loop: once we've triggered a break
                -- for this element, don't trigger again
                if break_before == "page" or break_before == "always" then
                    if not item.break_before_done then
                        if break_before == "always" or parameters.page_has_content then
                            item.break_before_done = true
                            return {
                                need_new_page = true,
                                continue_y_sp = margin_top + extra_margin,
                            }
                        end
                    end
                end

                -- Check if object fits on current page
                -- The bottom margin may extend beyond the page (it is
                -- truncated at a page break anyway).
                if obj_height - margin_bottom_block > remaining_height then
                    -- Check if object has dont_format attribute (e.g. table parts that shouldn't be split)
                    local dont_split = node.has_attribute(obj, publisher.att_dont_format)

                    -- Object doesn't fit - try to split it (unless dont_split is set)
                    if obj.id == publisher.vlist_node and remaining_height > 0 and not dont_split then
                        -- Use vsplit to split the object
                        local split_param = {
                            maxheight = remaining_height,
                            balance = 1,
                        }
                        local objects_for_split = { obj }
                        local first_part = publisher.page_helpers.vsplit(objects_for_split, split_param)

                        if first_part and first_part.height > 0 then
                            -- Output the first part
                            local x_sp = 0
                            publisher.page_helpers.output_absolute_position({
                                nodelist = first_part,
                                x = x_sp + offset_x,
                                y = actual_y + offset_y,
                                allocate = (parameters.allocate ~= "no"),
                                grid = cg,
                            })
                            current_y_sp = actual_y + first_part.height + first_part.depth
                            parameters.page_has_content = true

                            -- If there's remaining content, store it for next page
                            if objects_for_split[1] then
                                item.obj = objects_for_split[1]
                                -- the top margin stays with the first part
                                item.margintop = 0
                                -- Don't increment obj_index - we'll continue with the rest
                                return {
                                    need_new_page = true,
                                    continue_y_sp = margin_top + extra_margin,
                                }
                            else
                                -- All content fit after split
                                ret._prev_margin_bottom = margin_bottom_block
                                elem_state.obj_index = elem_state.obj_index + 1
                            end
                        else
                            -- Couldn't split (e.g., single line too tall) - go to new page
                            -- But we must update item.obj with the remaining content from vsplit
                            -- because vsplit may have consumed/modified the original node
                            if objects_for_split[1] then
                                item.obj = objects_for_split[1]
                            end
                            if parameters.page_has_content then
                                return {
                                    need_new_page = true,
                                    continue_y_sp = margin_top + extra_margin,
                                }
                            end
                            -- If page is empty, output anyway (avoid infinite loop)
                            local x_sp = 0
                            publisher.page_helpers.output_absolute_position({
                                nodelist = obj,
                                x = x_sp + offset_x,
                                y = actual_y + offset_y,
                                allocate = (parameters.allocate ~= "no"),
                                grid = cg,
                            })
                            current_y_sp = actual_y + obj_height
                            ret._prev_margin_bottom = margin_bottom_block
                            parameters.page_has_content = true
                            elem_state.obj_index = elem_state.obj_index + 1
                        end
                    elseif parameters.page_has_content then
                        -- Can't split (not a vbox) and page has content - go to new page
                        return {
                            need_new_page = true,
                            continue_y_sp = margin_top + extra_margin,
                        }
                    else
                        -- Page is empty, output anyway to avoid infinite loop
                        local x_sp = 0
                        publisher.page_helpers.output_absolute_position({
                            nodelist = obj,
                            x = x_sp + offset_x,
                            y = actual_y + offset_y,
                            allocate = (parameters.allocate ~= "no"),
                            grid = cg,
                        })
                        current_y_sp = actual_y + obj_height
                        ret._prev_margin_bottom = margin_bottom_block
                        parameters.page_has_content = true
                        elem_state.obj_index = elem_state.obj_index + 1
                    end
                else
                    -- Object fits - output it normally
                    local x_sp = 0
                    publisher.page_helpers.output_absolute_position({
                        nodelist = obj,
                        x = x_sp + offset_x,
                        y = actual_y + offset_y,
                        allocate = (parameters.allocate ~= "no"),
                        grid = cg,
                    })

                    -- Update position for next object
                    current_y_sp = actual_y + obj_height
                    ret._prev_margin_bottom = margin_bottom_block
                    parameters.page_has_content = true
                    elem_state.obj_index = elem_state.obj_index + 1
                end
            end

            -- Move to next element only if all objects of current element are done
            if elem_state.obj_index > #objects then
                ret._element_index = ret._element_index + 1
            else
                -- Still have objects to output, but we hit a page break
                -- Don't increment element_index, continue with remaining objects next time
                break
            end

            ::continue_outer_loop::
        end

        -- Flush any remaining pending output at the end
        if ret._pending_output and ret._element_index > #elements then
            local x_sp = 0
            for pi = 1, #ret._pending_output do
                local pitem = ret._pending_output[pi]
                local pobj = pitem.obj
                local pheight = pobj.height + pobj.depth
                local pmargin_top = pitem.margintop
                local pmargin_bottom = pitem.marginbottom

                local margin_overlap = math.min(ret._prev_margin_bottom, pmargin_top)
                if continued and not parameters.page_has_content then
                    margin_overlap = pmargin_top
                end
                local pactual_y = current_y_sp - margin_overlap

                -- Check if it fits
                local remaining_height = parameters.page_height_sp - pactual_y
                if pheight > remaining_height and parameters.page_has_content then
                    return {
                        need_new_page = true,
                        continue_y_sp = margin_top + extra_margin,
                    }
                end

                publisher.page_helpers.output_absolute_position({
                    nodelist = pobj,
                    x = x_sp + offset_x,
                    y = pactual_y + offset_y,
                    allocate = (parameters.allocate ~= "no"),
                    grid = cg,
                })

                current_y_sp = pactual_y + pheight
                ret._prev_margin_bottom = pmargin_bottom
                parameters.page_has_content = true
            end
            ret._pending_output = nil
        end

        -- Check if all elements are done (and no pending output left)
        local all_done = ret._element_index > #elements and not ret._pending_output
        return {
            done = all_done,
            final_y_sp = current_y_sp,
        }
    end

    -- Mark this as HTML content for Output command detection
    ret.is_html_content = true

    return ret
end

-- HSpace
-- ------
-- Create a horizontal space that stretches up to infinity
---@param layoutxml table
---@param dataxml table
---@return any
function commands.hspace(layoutxml, dataxml)
    -- A length in em refers to the font of the paragraph and is resolved
    -- when the paragraph is built, other lengths right away.
    local function read_length(attname)
        local raw = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, attname, "string")
        local em = raw and tonumber(string.match(raw, "^%s*([-+]?[%d.]+)em%s*$"))
        if em then
            return function(options)
                local fam = publisher.fonts.lookup_fontfamily_number_instance[options.fontfamily]
                    or publisher.fonts.lookup_fontfamily_number_instance[1]
                return math.round(em * fam.size)
            end
        end
        local sp = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, attname, "length_sp")
        return function()
            return sp
        end
    end
    local get_width = read_length("width")
    local get_minwidth = read_length("minwidth")
    local leadertext = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "leader", "string")
    local get_leaderwd = read_length("leader-width")
    local a = publisher.par:new(nil, "hspace")

    -- We insert a function that gets called in paragraph creation
    local ud = node.new("whatsit", "user_defined")
    ud.type = 108
    ud.value = function(options)
        local width, minwidth, leaderwd = get_width(options), get_minwidth(options), get_leaderwd(options)
        local n
        if width == nil then
            n = set_glue(nil, { width = minwidth or 0, stretch = 2 ^ 16, stretch_order = 3 })
        else
            n = set_glue(nil, { width = tonumber(width) })
            -- Mark fixed-width HSpace so fix_justification does not replace
            -- the width with the font's interword space (see nodes.lua).
            publisher.attribute_helpers.setprop(n, "hspace_fixed", true)
        end
        -- text extraction sees a space here (interwordspace)
        publisher.attribute_helpers.setprop(n, "textseparator", true)
        if leadertext then
            n.subtype = 100
            n.leader = publisher.nodes.mknodes(leadertext, options)
            node.set_attribute(n.leader, publisher.att_leaderwd, leaderwd or -1)
            if publisher.options.format == "PDF/UA" then
                -- leaders (dots in a table of contents) are decoration
                publisher.attribute_helpers.setprop(n, "role", publisher.structure_tree.get_rolenum("Artifact"))
            end
        end

        local p1, p2
        p1 = node.new("penalty")
        p1.penalty = 0
        p2 = node.new("penalty")
        p2.penalty = 10000
        local h1 = node.new("hlist")

        -- TODO: also copy all other attributes necessary for styling
        local att_tbl = { color = options.color, hyperlink = options.hyperlink }

        publisher.attribute_helpers.set_attributes(p1, att_tbl)
        publisher.attribute_helpers.set_attributes(p2, att_tbl)
        publisher.attribute_helpers.set_attributes(h1, att_tbl)
        publisher.attribute_helpers.set_attributes(n, att_tbl)

        node.insert_after(p1, p1, h1)
        node.insert_after(p1, h1, p2)
        node.insert_after(p1, p2, n)
        return p1
    end
    a:append(ud, {})
    return a
end

-- Hyphenation
-- -----------
-- The contents of this element must be a string such as `hy-phen-ation`.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.hyphenation(layoutxml, dataxml)
    local languagename = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "language", "string")
    local languagecode
    if languagename then
        languagecode = publisher.language.get_languagecode(languagename)
    else
        languagecode = publisher.defaultlanguage
    end

    local l = publisher.language.get_language(languagecode)
    lang.hyphenation(l.l, layoutxml[1])
end

-- Include
-- -------
-- Dummy element for use in files that are included by the `xi:include` instruction.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.include(layoutxml, dataxml)
    return publisher.dispatch.dispatch(layoutxml, dataxml)
end

local box_lookup = {
    ["artbox"] = "art",
    ["cropbox"] = "crop",
    ["trimbox"] = "trim",
    ["mediabox"] = "media",
    ["bleedbox"] = "bleed",
}

-- Image
-- -----
-- Load an image from a file. To be used in a table cell and PlaceObject.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.image(layoutxml, dataxml)
    local bleed = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "bleed", "string")
    local clip = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "clip", "boolean")
    local description = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "description", "string")
    local dpiwarn = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "dpiwarn", "number")
    local fallback = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "fallback", "string")
    local filename = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "file", "string")
    local height = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "height", "string")
    local imageshape = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "imageshape", "boolean", false)
    local imagetype = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "imagetype", "string")
    local language_name = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "language", "string")
    local margin_bottom = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "margin-bottom", "length_sp")
    local margin_left = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "margin-left", "length_sp")
    local margin_right = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "margin-right", "length_sp")
    local margin_top = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "margin-top", "length_sp")
    -- deprecated since 2.7.5:
    local max_box = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "maxsize", "string")
    local maxheight = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "maxheight", "string")
    local maxwidth = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "maxwidth", "string")
    local minheight = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "minheight", "string")
    local minwidth = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "minwidth", "string")
    local opacity = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "opacity", "number")
    local page = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "page", "number")
    local parent = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "parent", "string")
    local role = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "role", "string", "Figure")
    local rotate = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "rotate", "number")
    local stretch = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "stretch", "boolean", false)
    local url = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "href", "string")
    local valign = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "vertical-align", "string")
    local vis_box = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "visiblebox", "string")
    local width = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "width", "string")

    local css_rules, css_important = publisher.css:rules()

    -- fallback for older versions (< 2.7.5)
    vis_box = vis_box or max_box

    local attribute = {
        ["padding-top"] = "length",
        ["padding-right"] = "length",
        ["padding-bottom"] = "length",
        ["padding-left"] = "length",
        ["padding"] = "length",
    }
    local tab = {}
    if css_rules and type(css_rules) == "table" then
        for k, v in pairs(css_rules) do
            tab[k] = v
        end
    end

    local tmpattr
    local attributes_set = {}
    for attname, atttyp in pairs(attribute) do
        tmpattr = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, attname, atttyp)
        if tmpattr then
            tab[attname] = tmpattr
            attributes_set[attname] = true
        end
    end
    publisher.cssstyle.padding_attribute_precedence(tab, attributes_set)
    -- !important declarations take precedence over the attributes
    for k in pairs(css_important) do
        tab[k] = css_rules[k]
    end
    if tab["padding"] then
        tab.padding_top = tex.sp(tab["padding"])
        tab.padding_bottom = tab.padding_top
        tab.padding_left = tab.padding_top
        tab.padding_right = tab.padding_top
    end
    if tab["padding-top"] then
        tab.padding_top = tex.sp(tab["padding-top"])
    end
    if tab["padding-bottom"] then
        tab.padding_bottom = tex.sp(tab["padding-bottom"])
    end
    if tab["padding-left"] then
        tab.padding_left = tex.sp(tab["padding-left"])
    end
    if tab["padding-right"] then
        tab.padding_right = tex.sp(tab["padding-right"])
    end

    -- width = 100%  => take width from surrounding area
    -- auto on any value ({max,min}?{width,height}) is default

    local children = publisher.dispatch.dispatch(layoutxml, dataxml)
    if #children > 0 then
        if not imagetype then
            main.log("error", "Cannot handle image without imagetype")
            filename = nil
        elseif imagetype == "metapost" then
            return publisher.drawing.do_metapostimage(dataxml, children[1].contents, width, height, clip)
        else
            main.log("info", string.format("Image: found %q contents", imagetype or "?"))
            local elt = children[1]
            local contents = publisher.xml_helpers.element_contents(elt)
            if publisher.xml_helpers.elementname(elt) == "Value" and type(contents) == "table" then
                contents = publisher.xml_helpers.xml_stringvalue(contents)
            end
            -- The image_handler user callback gets the first chance. When it
            -- returns nil, the imagehandler configuration applies as before.
            local newfilename, handled = publisher.usercallbacks.convert_contents(contents, imagetype)
            if handled then
                filename = newfilename
            else
                local ih = publisher.imagehandler[imagetype]
                if not ih then
                    main.log("error", string.format("No imagehandler for image type %s found.", imagetype))
                else
                    filename = splib.convertcontents(contents, ih)
                end
            end
        end
    end

    filename = filename or url

    if filename and string.match(filename, "%.mp$") then
        local mpfile, msg = io.open(filename, "r")
        if mpfile == nil then
            main.log("error", msg or "could not open file")
            return nil
        end
        local contents = mpfile:read("*a")
        mpfile:close()
        return publisher.drawing.do_metapostimage(dataxml, contents, width, height, clip)
    end

    if filename then
        local ph_w, ph_h = string.match(filename, "^placeholder://(%d+)x(%d+)$")
        if ph_w and ph_h then
            local contents = publisher.drawing.placeholder_metapost(tonumber(ph_w) or 0, tonumber(ph_h) or 0)
            return publisher.drawing.do_metapostimage(dataxml, contents, width, height, clip)
        end
    end

    local imageinfo
    imageinfo = publisher.images.new_image(filename, page, box_lookup[vis_box] or "crop", fallback, imageshape)

    local image = img.copy(imageinfo.img)
    if rotate then
        if rotate == -90 or rotate == 270 then
            image.transform = 1
            image.height, image.width = image.width, image.height
        elseif rotate == 90 or rotate == -270 then
            image.transform = 3
            image.height, image.width = image.width, image.height
        elseif rotate == 180 or rotate == -180 then
            image.transform = 2
        elseif rotate == 0 or rotate == 360 or rotate == 360 then
            image.transform = 0
        else
            main.log("error", "Image/rotate: rotation must be between -360 and 360 and given in multiple of 90")
        end
    end

    height = publisher.images.set_image_length(dataxml, height, "height") or image.height
    width = publisher.images.set_image_length(dataxml, width, "width") or image.width
    minheight = publisher.images.set_image_length(dataxml, minheight, "height") or 0
    minwidth = publisher.images.set_image_length(dataxml, minwidth, "width") or 0
    maxheight = publisher.images.set_image_length(dataxml, maxheight, "height") or publisher.maxdimen
    maxwidth = publisher.images.set_image_length(dataxml, maxwidth, "width") or publisher.maxdimen

    if not clip then
        width, height = publisher.images.calculate_image_width_height(
            image,
            width,
            height,
            minwidth,
            minheight,
            maxwidth,
            maxheight,
            stretch
        )

        local destdpi = tonumber(publisher.options.dpi)
        if publisher.options.dpi then
            if not publisher.pro then
                main.log("error", "Image reduction is a pro feature")
                publisher.has_pro_error = true
            else
                if image.imagetype == "pdf" then
                    main.log("info", "Unsupported image type PDF for resize", "filename", filename)
                else
                    local destpx_x = math.round(destdpi * width / publisher.factor / 72, 0)
                    local destpx_y = math.round(destdpi * height / publisher.factor / 72, 0)

                    filename = publisher.images.reload_image(image.filepath, image.imagetype, destpx_x, destpx_y)
                    if filename then
                        imageinfo = publisher.images.new_image(
                            filename,
                            page,
                            box_lookup[vis_box] or "crop",
                            fallback,
                            imageshape
                        )
                        image = img.copy(imageinfo.img)
                    end
                end
            end
        end

        if dpiwarn then
            local inch_x = width / publisher.factor / 72
            local inch_y = height / publisher.factor / 72
            if (image.xsize / inch_x) < dpiwarn then
                main.log(
                    "warn",
                    "Image DPI value to small (horizontal)",
                    "rendered",
                    tostring(math.floor(image.xsize / inch_x)),
                    "requested minimum",
                    tostring(dpiwarn),
                    "filename",
                    filename
                )
            end
            if (image.ysize / inch_y) < dpiwarn then
                main.log(
                    "warn",
                    "Image DPI value to small (vertical)",
                    "rendered",
                    tostring(math.floor(image.ysize / inch_y)),
                    "requested minimum",
                    tostring(dpiwarn),
                    "filename",
                    filename
                )
            end
        end
    end

    if bleed and bleed == "auto" then
        local col, row
        col = dataxml.vars["__column"]
        row = dataxml.vars["__row"]
        if col == 0 then
            tab.padding_left = (tab.padding_left or 0) - (publisher.options.trim or 0)
            if width == publisher.options.pagewidth then
                tab.padding_right = (tab.padding_right or 0) - (publisher.options.trim or 0)
            end
        elseif publisher.options.pagewidth - col - width < 100 then
            tab.padding_right = (tab.padding_right or 0) - (publisher.options.trim or 0)
        end
        if row == 0 then
            tab.padding_top = (tab.padding_top or 0) - (publisher.options.trim or 0)
            if height == publisher.options.pageheight then
                tab.padding_bottom = (tab.padding_bottom or 0) - (publisher.options.trim or 0)
            end
        elseif publisher.options.pageheight - row - height < 100 then
            tab.padding_bottom = (tab.padding_bottom or 0) - (publisher.options.trim or 0)
        end
    end

    local overshoot
    if clip then
        local stretch_shrink
        if image.orientation > 4 then
            -- rotated, perhaps mirrored
            local image_xsize, image_ysize = image.xsize, image.ysize
            if width / image_xsize > height / image_ysize then
                stretch_shrink = width / image_ysize
                overshoot = math.round((image_xsize * stretch_shrink - height) / publisher.factor / 2, 3)
                overshoot = -overshoot
            else
                stretch_shrink = height / image_xsize
                overshoot = math.round((image_ysize * stretch_shrink - width) / publisher.factor / 2, 3)
            end
            width = image_ysize * stretch_shrink
            height = image_xsize * stretch_shrink
        else
            -- no rotation, but maybe mirrored
            if width / image.xsize > height / image.ysize then
                stretch_shrink = width / image.xsize
                overshoot = math.round((image.ysize * stretch_shrink - height) / publisher.factor / 2, 3)
                overshoot = -overshoot
            else
                stretch_shrink = height / image.ysize
                overshoot = math.round((image.xsize * stretch_shrink - width) / publisher.factor / 2, 3)
            end

            width = image.xsize * stretch_shrink
            height = image.ysize * stretch_shrink
        end
    end

    local padding_shift_left, padding_shift_up = 0, 0

    if tab.padding_left then
        width = width - tab.padding_left
        padding_shift_left = padding_shift_left - tab.padding_left
    end
    if tab.padding_right then
        width = width - tab.padding_right
    end

    if tab.padding_bottom then
        height = height - tab.padding_bottom
    end
    if tab.padding_top then
        height = height - tab.padding_top
        padding_shift_up = padding_shift_up - tab.padding_top
    end

    image.width = width
    image.height = height

    local imagenode = img.node(image)
    if publisher.options.format == "PDF/UA" then
        local figrole = publisher.structure_tree.get_rolenum(role)
        publisher.attribute_helpers.setprop(imagenode, "role", figrole)
        if parent then
            publisher.attribute_helpers.setprop(imagenode, "parent", parent)
        end
        publisher.rolecounter = publisher.rolecounter + 1
        publisher.attribute_helpers.setprop(imagenode, "rolecounter", publisher.rolecounter)
        publisher.attribute_helpers.setprop(imagenode, "alttext", description)
        -- The language of the description. A figure has no text of its
        -- own, so /Lang of the element applies to /Alt only.
        if language_name then
            local langtag = publisher.nodes.langtag(publisher.language.get_languagecode(language_name))
            publisher.attribute_helpers.setprop(imagenode, "langtag", langtag)
        end
    end

    if opacity then
        -- Wrap the image in a Form XObject with a transparency group so that
        -- the external opacity setting applies to the entire image as a unit,
        -- rather than being overridden by graphics state changes inside the
        -- embedded PDF.
        local ibox = node.hpack(imagenode)
        local group_attr = "/Group << /Type /Group /S /Transparency /I true /CS /DeviceRGB >>"
        local idx = tex.saveboxresource(ibox, group_attr, nil, true)
        imagenode = assert(tex.useboxresource(idx, width, height, 0))
        publisher.drawing.transparentcolorstack()
        publisher.attribute_helpers.setprop(imagenode, "opacity", opacity)
    end
    local head, hbox = imagenode, imagenode
    if margin_left then
        local g = node.new("glue")
        g.width = tex.sp(margin_left) or 0
        head = node.insert_before(head, imagenode, g)
    end

    if margin_right then
        local g = node.new("glue")
        g.width = tex.sp(margin_right) or 0
        head = node.insert_after(head, imagenode, g)
    end

    if margin_left or margin_right then
        head = node.hpack(head)
        hbox = head
    end

    if margin_top then
        local g = node.new("glue")
        g.width = tex.sp(margin_top) or 0
        head = node.insert_before(head, hbox, g)
    end

    if margin_bottom then
        local g = node.new("glue")
        g.width = tex.sp(margin_bottom) or 0
        head = node.insert_after(head, hbox, g)
    end

    if margin_left or margin_right or margin_top or margin_bottom then
        imagenode = node.vpack(head)
    end

    local box
    if clip then
        local shift_left, shift_up = 0, 0
        local a = node.new("whatsit", "pdf_literal")
        local ht = math.round(height / publisher.factor, 4)
        local wd = math.round(width / publisher.factor, 4)
        local right, left, top, bottom
        -- overshoot > 0 if image is too wide else < 0
        if overshoot > 0 then
            right = wd - overshoot
            left = overshoot
            top = ht
            bottom = 0
            shift_left = left * publisher.factor
        else
            right = wd
            left = 0
            top = ht + overshoot
            bottom = -overshoot
            shift_up = bottom * publisher.factor
        end
        left = math.round(left, 3)
        right = math.round(right, 3)
        top = math.round(top, 3)
        bottom = math.round(bottom, 3)

        local pdf_save = node.new("whatsit", "pdf_save")
        local pdf_restore = node.new("whatsit", "pdf_restore")

        a.data =
            string.format("%g %g m %g %g l %g %g l %g %g l W n ", left, bottom, right, bottom, right, top, left, top)
        node.insert_after(pdf_save, pdf_save, a)
        node.insert_after(a, a, imagenode)
        box = node.hpack(pdf_save)
        box.depth = 0
        node.insert_after(box, node.tail(box), pdf_restore)
        box = node.vpack(box)

        local g = set_glue(nil, { width = -1 * shift_left })
        g = node.insert_after(g, g, box)
        box = node.hpack(g)

        g = set_glue(nil, { width = -1 * shift_up })
        g = node.insert_after(g, g, box)
        box = node.vpack(g)

        box.height = height - 2 * shift_up - padding_shift_up
        box.width = width - 2 * shift_left - padding_shift_left

        node.set_attribute(box, publisher.att_shift_left, padding_shift_left)
        node.set_attribute(box, publisher.att_shift_up, padding_shift_up)
    else
        box = node.vpack(imagenode)
        publisher.attribute_helpers.setprop(box, "origin", "image")
        node.set_attribute(box, publisher.att_lineheight, box.height)
        node.set_attribute(box, publisher.att_shift_left, padding_shift_left)
        node.set_attribute(box, publisher.att_shift_up, padding_shift_up)
        box.width = box.width - padding_shift_left
        box.height = box.height - padding_shift_up
    end
    if valign then
        publisher.attribute_helpers.setprop(box, "vertical-align", valign)
    end
    if publisher.options.showobjects then
        box = publisher.drawing.boxit(box)
    end
    return { box, imageinfo.allocate }
end

-- Initial
-- -------
-- Insert a decorated letter (or more than one) at the beginning of the paragraph.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.initial(layoutxml, dataxml)
    local colorname = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "color", "string")
    local fontname = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "fontface", "string")
    local fontfamilyname =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "fontfamily", "string", fontname)
    local padding_left = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "padding-left", "length_sp", 0)
    local padding_right =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "padding-right", "length_sp", 0)
    local padding_top = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "padding-top", "length_sp", 0)
    local padding_bottom =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "padding-bottom", "length_sp", 0)
    local role = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "role", "string")
    local actualtext = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "actualtext", "string")
    local language_name = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "language", "string")
    if fontname then
        main.log(
            "warn",
            "Initial/fontface is deprecated and will be removed in version 5. Please use fontfamily instead"
        )
    end

    local fontfamily = 0
    if fontfamilyname then
        fontfamily = publisher.fonts.lookup_fontfamily_name_number[fontfamilyname]
        if fontfamily == nil then
            main.log("error", string.format("Fontfamily %q not found.", fontfamilyname))
            fontfamily = 0
        end
    end

    local tab = publisher.dispatch.dispatch(layoutxml, dataxml)
    local initialvalue
    for _, j in ipairs(tab) do
        if
            publisher.xml_helpers.elementname(j) == "Value"
            and type(publisher.xml_helpers.element_contents(j)) == "table"
        then
            initialvalue = publisher.xpath.string_value(publisher.xml_helpers.element_contents(j))
        else
            initialvalue = publisher.xml_helpers.element_contents(j)
        end
    end
    -- Without the bidi algorithm HarfBuzz shapes Arabic digits like Arabic
    -- letters from right to left, so a chapter number such as ١٢ would come
    -- out reversed. The bidi algorithm keeps numbers left to right.
    local bidi = type(initialvalue) == "string" and publisher.nodes.has_rtl(initialvalue)
    local box
    box = publisher.nodes.mknodes(initialvalue, {
        fontfamily = fontfamily,
        color = colors_module.get_colorindex_from_name(colorname, "black"),
        bidi = bidi,
    })
    box = publisher.nodes.addstrut(box, "head", "initial")
    publisher.nodes.finish_par(box, nil, {})
    box = node.hpack(box)
    ---@type Node
    local head = box
    if padding_left and padding_left ~= 0 then
        head = node.insert_before(box, box, publisher.nodes.make_glue({ width = padding_left }))
    end
    if padding_right and padding_right ~= 0 then
        head = node.insert_after(head, box, publisher.nodes.make_glue({ width = padding_right }))
    end
    box = node.hpack(head)
    head = box

    if padding_top and padding_top ~= 0 then
        head = node.insert_before(box, box, publisher.nodes.make_glue({ width = padding_top }))
    end
    if padding_bottom and padding_bottom ~= 0 then
        head = node.insert_after(head, box, publisher.nodes.make_glue({ width = padding_bottom }))
    end
    box = node.vpack(head)
    if role and publisher.options.format == "PDF/UA" then
        -- The initial becomes an element of its own before the paragraph,
        -- see par.lua.
        local rolenum = publisher.structure_tree.get_rolenum(role)
        if rolenum then
            publisher.rolecounter = publisher.rolecounter + 1
            publisher.attribute_helpers.setprop(box, "initialrole", rolenum)
            publisher.attribute_helpers.setprop(box, "initialrolecounter", publisher.rolecounter)
            publisher.attribute_helpers.setprop(box, "initialactualtext", actualtext)
            -- The language of the element (and its actual text), false if
            -- it is the language of the document.
            if language_name then
                local code = publisher.language.get_languagecode(language_name)
                publisher.attribute_helpers.setprop(box, "initiallangtag", publisher.nodes.wordlanguage(code) or false)
            end
        end
    elseif publisher.options.format == "PDF/UA" then
        if actualtext then
            main.log("warn", "Initial: actualtext needs a role", "actualtext", actualtext)
        end
        if language_name then
            main.log("warn", "Initial: language needs a role", "language", language_name)
        end
    end

    return box
end

-- InsertPages
-- -----------
-- Insert previously saved pages with SavePages
---@param layoutxml table
---@param dataxml table
---@return any
function commands.insert_pages(layoutxml, dataxml)
    local pagestore_name = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "name", "string")
    local pages = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "pages", "number")

    local current_pagenumber = publisher.current_pagenumber
    local thispagestore = publisher.pagestore[pagestore_name]
    if not thispagestore then
        -- Forward mode: re-order pages
        if not pages then
            main.log("error", "For future mode please provide the number of pages to insert.")
            return
        end
        local thispage = publisher.pages[current_pagenumber]
        main.log("info", "InsertPages forward mode", "pages", pages, "insert at page", current_pagenumber)
        local savenextpage = publisher.nextpage
        publisher.nextpage = nil
        -- If we insert before the first page, we don't need to to anything.
        -- Otherwise finish the current page.
        -- This duplicates code in publisher#initialize_luatex_and_generate_pdf
        if publisher.page_helpers.page_initialized_p(current_pagenumber) and current_pagenumber > 1 then
            publisher.page_helpers.dothingsbeforeoutput(thispage, dataxml)
            local n = node.vpack(publisher.pages[current_pagenumber].pagebox)
            publisher.page_helpers.shipout(n, current_pagenumber)
            current_pagenumber = current_pagenumber + 1
        end

        -- Increase the page number and remember where we want to insert
        -- the reserved pages (publisher.pagestore)
        -- the pagenum_tbl is used in the callback
        publisher.total_inserted_pages = publisher.total_inserted_pages + pages
        local new_pagenumber = current_pagenumber + pages
        publisher.current_pagenumber = new_pagenumber
        publisher.pagestore[pagestore_name] =
            { pages, current_pagenumber, #publisher.bookmarks, pagetype = savenextpage }
        publisher.forward_pagestore[pagestore_name] = true
        publisher.nextpage = nil
        return
    end
    local tmp = publisher.pages[publisher.current_pagenumber]
    if not tmp and not publisher.pages_shippedout[current_pagenumber - 1] then
        publisher.page_helpers.setup_page(publisher.current_pagenumber, "insert_pages", dataxml)
        current_pagenumber = publisher.current_pagenumber
    end
    main.log("info", "InsertPages backward mode", "name", pagestore_name)
    for i = 1, #thispagestore do
        -- Stored pages bypass pages.shipout(), so the TrimBox/BleedBox
        -- page attributes must be set here.
        thispagestore.grids[i]:trimbox(publisher.options.crop)
        formfields.process_page(thispagestore[i])
        if publisher.page_helpers.interwordspace_active() then
            publisher.nodes.insert_interword_spaces(thispagestore[i])
        end
        if publisher.page_helpers.logicaltextorder_active() then
            publisher.nodes.insert_actualtext(thispagestore[i])
        end
        tex.box[666] = thispagestore[i]
        publisher.pagenum_tbl[#publisher.pagenum_tbl + 1] = current_pagenumber
        tex.shipout(666)
    end
    publisher.pagestore[pagestore_name] = nil
    publisher.current_pagenumber = publisher.current_pagenumber + #thispagestore
end

-- Italic text (`<I>`)
-- -------------------
-- Set the contents of this element in italic text
---@param layoutxml table
---@param dataxml table
---@return any
function commands.italic(layoutxml, dataxml)
    local p = publisher.par:new(nil, "I")
    local tab = publisher.dispatch.dispatch(layoutxml, dataxml)
    for _, j in ipairs(tab) do
        local c = publisher.xml_helpers.element_contents(j)
        p:append(c, { italic = 1 })
    end
    return p
end

-- PDF/UA: the chain of the enclosing list structure elements (L, LI,
-- LBody, ...) while the children of a list or list item are dispatched.
-- Each entry is `{ id = ..., role = ..., parentid = ... }`, outermost first.
---@type table[]?
local list_struct_chain = nil

-- Returns a copy of `chain` with `entry` appended.
---@param chain table[]?
---@param entry table
---@return table[]
local function chain_with(chain, entry)
    local ret = {}
    if chain then
        for i = 1, #chain do
            ret[i] = chain[i]
        end
    end
    ret[#ret + 1] = entry
    return ret
end

-- List item (`<Li>`)
-- ------------------
-- An entry of an ordered or unordered list. Nested lists inside the item
-- are returned in the field `sublists` of the paragraph.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.li(layoutxml, dataxml)
    local p = publisher.par:new(nil, "li")
    local sublists
    local struct_li
    local outer_chain = list_struct_chain
    if publisher.options.format == "PDF/UA" then
        -- Reserve the ids of the LI and LBody structure elements now, so
        -- that nested lists can be placed inside the LBody.
        publisher.rolecounter = publisher.rolecounter + 1
        local li_counter = publisher.rolecounter
        publisher.rolecounter = publisher.rolecounter + 1
        local lbody_counter = publisher.rolecounter
        struct_li = {
            li_id = "LI_" .. li_counter,
            li_counter = li_counter,
            lbody_id = "LBody_" .. lbody_counter,
            lbody_counter = lbody_counter,
        }
        local parentid = outer_chain and outer_chain[#outer_chain].id or "doc"
        local chain = chain_with(outer_chain, { id = struct_li.li_id, role = "LI", parentid = parentid })
        list_struct_chain = chain_with(chain, { id = struct_li.lbody_id, role = "LBody", parentid = struct_li.li_id })
    end
    local tab = publisher.dispatch.dispatch(layoutxml, dataxml)
    list_struct_chain = outer_chain
    p.struct_li = struct_li
    for _, j in ipairs(tab) do
        local eltname = publisher.xml_helpers.elementname(j)
        local c = publisher.xml_helpers.element_contents(j)
        if eltname == "Ul" or eltname == "Ol" then
            -- A nested list. Its paragraphs are already indented, they are
            -- placed after the paragraph of this item by the enclosing list.
            sublists = sublists or {}
            for _, sub in ipairs(c) do
                sublists[#sublists + 1] = sub
            end
        else
            p:append(c, { padding_left = 0 })
        end
    end
    p.sublists = sublists
    return p
end

-- Load Fontfile
-- -------------
-- Load a given font file (`name`).
-- Actually the font file is not loaded yet, only stored in a table. See `publisher.font#load_fontfile()`.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.load_fontfile(layoutxml, dataxml)
    local features = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "features", "string")
    local filename = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "filename", "string")
    local marginprotrusion =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "marginprotrusion", "number")
    local mode = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "mode", "string")
    if mode == "fontforge" then
        main.log(
            "error",
            "The fontforge font loader has been removed in version 6.0",
            "help",
            'remove mode="fontforge" from LoadFontfile'
        )
        exit(false)
    end
    local name = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "name", "string")
    local osf = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "oldstylefigures", "boolean")
    local shrink = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "shrink", "number")
    local smcp = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "smallcaps", "string")
    local space = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "space", "number")
    local spacefromfont = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "spacefromfont", "boolean")
    local step = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "step", "number")
    local stretch = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "stretch", "number")
    local weight = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "weight", "number")
    local width = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "width", "number")

    local fallbacks = {}
    local axes = {}
    for _, v in ipairs(layoutxml) do
        if type(v) == "table" then
            if v[".__local_name"] == "Fallback" then
                fallbacks[#fallbacks + 1] = v[".__attributes"].filename
            elseif v[".__local_name"] == "Axis" then
                local axis_name, axis_value
                axis_name = v[".__attributes"].name
                axis_value = tonumber(v[".__attributes"].value)
                if axis_name and axis_value then
                    axes[axis_name] = axis_value
                end
            end
        end
    end

    -- Shortcut attributes override Axis child elements
    if weight then
        axes["wght"] = weight
    end
    if width then
        axes["wdth"] = width
    end

    -- Variable font: pin axes via harfbuzz subsetting
    if next(axes) then
        if not publisher.hasharfbuzzsubset then
            main.log("error", "Variable fonts require the luaharfbuzzsubset library")
        else
            if publisher.lowercase then
                filename = unicode.utf8.lower(filename)
            end
            local filepath = kpse.find_file(filename)
            if not filepath then
                main.log("error", string.format("Variable font file %q not found", filename))
            else
                local face = publisher.harfbuzz.Face.new(filepath)
                local input = publisher.harfbuzzsubset.SubsetInput.new()
                input:keep_everything()

                for axis_tag, axis_val in pairs(axes) do
                    local tag = publisher.harfbuzz.Tag.new(axis_tag)
                    input:pin_axis_location(face, tag, axis_val)
                end

                local new_face = publisher.harfbuzzsubset.subset(face, input)
                local blob = new_face:blob()

                local tmpdir = os.getenv("SP_TEMPDIR")
                if tmpdir then
                    lfs.mkdir(tmpdir)
                    local outname = name:gsub("[^%w%-_]", "_") .. ".ttf"
                    local outpath = tmpdir .. publisher.os_separator .. outname
                    local fh, e = io.open(outpath, "wb")
                    if fh then
                        fh:write(blob:get_data())
                        fh:close()
                        filename = outpath
                        local axis_desc = {}
                        for k, v in pairs(axes) do
                            axis_desc[#axis_desc + 1] = k .. "=" .. v
                        end
                        main.log(
                            "info",
                            "Variable font instance created",
                            "axes",
                            table.concat(axis_desc, ","),
                            "file",
                            outpath
                        )
                    else
                        main.log("error", string.format("Could not write variable font instance: %s", e))
                    end
                else
                    main.log("error", "SP_TEMPDIR not set, cannot create variable font instance")
                end
            end
        end
    end

    -- space stays nil when the attribute is not given, so the fontloader can
    -- tell an explicit setting apart from spacefromfont. A missing boolean
    -- attribute comes back as a raw string, hence the comparison.
    local extra_parameter = {
        space = space,
        spacefromfont = spacefromfont == true,
        marginprotrusion = marginprotrusion or 0,
        fallbacks = fallbacks,
        shrink = shrink,
        stretch = stretch,
        step = step,
        otfeatures = {
            smcp = smcp == "yes",
            onum = osf == true,
            liga = false,
        },
    }
    if features then
        for _, fea in ipairs(string.explode(features, ",")) do
            local firstletter = string.sub(fea, 1, 1)
            if firstletter == "+" then
                local fname = string.sub(fea, 2, 5)
                extra_parameter.otfeatures[fname] = true
            elseif firstletter == "-" then
                local fname = string.sub(fea, 2, 5)
                extra_parameter.otfeatures[fname] = false
            else
                extra_parameter.otfeatures[fea] = true
            end
        end
    end

    if publisher.lowercase then
        filename = unicode.utf8.lower(filename)
    end
    main.log("info", "Load font file", "filename", filename or "?")
    local reload = publisher.fonts.is_registered(name)
    publisher.fonts.load_fontfile(name, filename, extra_parameter)
    if reload then
        publisher.fontfamilies.reload_fontface(name)
    end
end

-- Load Dataset
-- ------------
-- Load a data file (XML) and start processing its contents by calling the `Record`
-- elements in the layout file.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.load_dataset(layoutxml, dataxml)
    local path
    local filename = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "filename", "string")
    local name = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "name", "string")
    if filename then
        main.log("info", "Load data file", "filename", filename)
        path = kpse.find_file(filename)
    elseif name then
        name = tex.jobname .. "-" .. name .. ".xml"
        main.log("info", "Load data file", "filename", name)
        path = kpse.find_file(name)
    else
        main.log("error", "LoadDataset: no (file)name given.")
    end

    if path == nil then
        -- at the first run, the file does not exist. That's ok
        return
    end
    local root_name
    local tmp_data = publisher.xml_helpers.load_xml(name or filename)
    local tmpctx = publisher.xpath.context:new()
    tmpctx.xmldoc = { tmp_data }
    tmpctx.sequence = { tmp_data }

    local seq, msg = tmpctx:eval("local-name(root())")
    if msg then
        main.log("error", msg)
        return
    end
    local copysequence = dataxml.sequence
    local copyxmldoc = dataxml.xmldoc
    root_name = publisher.xpath.string_value(seq)
    tmpctx:execute("root()")
    dataxml.xmldoc = tmpctx.xmldoc
    dataxml.sequence = tmpctx.sequence
    publisher.dispatch.dispatch(publisher.data_dispatcher[""][root_name], dataxml)
    dataxml.sequence = copysequence
    dataxml.xmldoc = copyxmldoc
end

-- Loop
-- ----
-- Repeat the contents several times (given by the attribute select). If the attribute
-- `variable` is given, store the current loop value there, if not, it is stored
-- in the variable `_loopcounter`.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.loop(layoutxml, dataxml)
    local num
    local numstr = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "select", "string")
    local copysequence = dataxml.sequence
    local seq, msg = dataxml:eval(numstr)
    dataxml.sequence = copysequence
    if msg then
        main.log("error", msg)
        return
    end
    num, msg = publisher.xpath.number_value(seq)
    if msg then
        main.log("error", msg)
        return
    end
    if not num then
        main.log("error", string.format("loop: can't parse number given in the attribute select: %q", tostring(num)))
        return
    end
    local var = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "variable", "string")
    var = var or "_loopcounter"
    local ret = {}
    local tab
    for i = 1, num do
        dataxml.vars[var] = i
        tab = publisher.dispatch.dispatch(layoutxml, dataxml)
        for j = 1, #tab do
            ret[#ret + 1] = tab[j]
        end
    end
    return ret
end

-- Empty line
-- ----------
-- Create an empty row in the layout. Set the cursor to the next free line and
-- let an empty row between.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.emptyline(layoutxml, dataxml)
    main.log("warn", "EmptyLine is deprecated since 2.7.4. Use NextRow instead.")
    local areaname = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "area", "string")
    areaname = areaname or publisher.default_area or publisher.default_areaname
    local current_grid = assert(publisher.current_grid)
    local current_row = current_grid:find_suitable_row(1, current_grid:number_of_columns(), 1, areaname, nil, dataxml)
    if not current_row then
        current_grid:set_current_row(1)
    else
        current_grid:set_current_row(current_row + 1)
    end
    current_grid:set_current_column(1)
end

-- Makeindex
-- ---------
-- Generate an index from data
---@param layoutxml table
---@param dataxml table
---@return any
function commands.makeindex(layoutxml, dataxml)
    local selection, selectstring
    selectstring = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "select", "string")
    local sortkey = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "sortkey", "string")
    local sectionname = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "section", "string")
    local pagenumbername =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "pagenumber", "string", "page")

    local section, lastname, lastindex
    local lastfirstletter = ""
    local ret = {}

    local msg
    selection, msg = dataxml:eval(selectstring)
    if msg then
        main.log("error", msg)
    end

    publisher.utilities.stable_sort(selection, function(elta, eltb)
        return string.lower(elta[sortkey]) < string.lower(eltb[sortkey])
    end)

    for i = 1, #selection do
        local tmp = string.sub(selection[i][sortkey], 1, 1)
        if tmp == nil or tmp == "" then
            main.log("error", "Incorrect index entry - no contents?")
        else
            local startletter = string.upper(tmp)

            if startletter ~= lastfirstletter then
                -- create a new section
                section = {
                    [".__local_name"] = sectionname,
                    [".__name"] = sectionname,
                    [".__type"] = "element",
                    [".__attributes"] = {
                        name = startletter,
                    },
                    name = startletter,
                }
                ret[#ret + 1] = section
            end
            -- Add current entry to this section
            -- The current implementation only concatenates page numbers
            if selection[i].name == lastname and pagenumbername ~= "" then
                if not selection[lastindex][pagenumbername] then
                    main.log(
                        "error",
                        "Can't find the page number in the index entries. Did you set the pagenumber attribute in Makeindex?"
                    )
                else
                    selection[lastindex][pagenumbername] = selection[lastindex][pagenumbername]
                        .. ", "
                        .. selection[i][pagenumbername]
                    selection[lastindex][".__attributes"][pagenumbername] = selection[lastindex][".__attributes"][pagenumbername]
                        .. ", "
                        .. selection[i][".__attributes"][pagenumbername]
                end
            else
                lastindex = i
                lastname = selection[i].name
                section[#section + 1] = selection[i]
            end
            lastfirstletter = startletter
        end
    end
    return ret
end

-- Margin
-- ------
-- Set margin for this page.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.margin(layoutxml, dataxml)
    local left = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "left", "length_sp")
    local right = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "right", "length_sp")
    local top = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "top", "length_sp")
    local bottom = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "bottom", "length_sp")
    local inner = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "inner", "length_sp")
    local outer = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "outer", "length_sp")

    return function(page)
        if inner or outer then
            if page.grid.pagenumber % 2 == 0 then
                left = outer
                right = inner
            else
                left = inner
                right = outer
            end
        end
        page.grid:set_margin(left, top, right, bottom)
    end
end

-- Mark
-- ----
-- Set an invisible marker into the output (whatsit/user_defined)
---@param layoutxml table
---@param dataxml table
---@return any
function commands.mark(layoutxml, dataxml)
    local selection = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "select", "xpathraw")
    local append = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "append", "boolean")
    local pdftarget = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "pdftarget", "boolean")
    local shiftup = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "shiftup", "height_sp")
    local ret = {}
    if type(selection) == "table" then
        for _, v in ipairs(selection) do
            ret[#ret + 1] = {
                selection = publisher.xpath.string_value(v),
                append = append,
                pdftarget = pdftarget,
                shiftup = shiftup,
            }
        end
        return ret
    else
        main.log("error", "Unknown type in <Mark>")
    end
end

-- Math
-- ----
-- Typeset a MathML formula. The element body holds the MathML tree (root
-- element <math>, optional); the `display` attribute toggles between inline
-- and display style. The `fontfamily` attribute registers the math font on
-- first use.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.math(layoutxml, dataxml)
    local display = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "display", "boolean", false)
    local fontfamilyname = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "fontfamily", "string")

    -- Bootstrap: on first call with a fontfamily attribute, bind the family
    -- to math family 0. The script and scriptscript sizes are derived from
    -- the percentages in the font's MathConstants (0 in the font means
    -- "use the default"). A dedicated layout command should replace this
    -- eventually so several math fonts can coexist.
    if fontfamilyname and publisher.math.font_ready then
        if fontfamilyname ~= publisher.math.fontfamily_name then
            main.log(
                "warn",
                string.format(
                    "Math: only one math font per document is supported, fontfamily %q is ignored (using %q)",
                    fontfamilyname,
                    tostring(publisher.math.fontfamily_name)
                ),
                lineinfo(layoutxml)
            )
        end
    elseif fontfamilyname then
        local famnum = publisher.fonts.lookup_fontfamily_name_number[fontfamilyname]
        if famnum then
            local fam_tbl = publisher.fonts.lookup_fontfamily_number_instance[famnum]
            local instance = publisher.fonts.get_fontinstance(famnum, "normal")
            if instance then
                local fnt = font.getfont(instance)
                local mc = fnt and fnt.MathConstants or {}
                local script_pct = mc.ScriptPercentScaleDown
                if not script_pct or script_pct == 0 then
                    script_pct = 70
                end
                local scriptscript_pct = mc.ScriptScriptPercentScaleDown
                if not scriptscript_pct or scriptscript_pct == 0 then
                    scriptscript_pct = 50
                end
                local fontname = fam_tbl.fontfaceregular
                local size = fam_tbl.size
                local script_instance, scriptscript_instance
                if fontname then
                    script_instance =
                        publisher.fonts.get_fontinstance_by_name_size(fontname, math.floor(size * script_pct / 100))
                    scriptscript_instance = publisher.fonts.get_fontinstance_by_name_size(
                        fontname,
                        math.floor(size * scriptscript_pct / 100)
                    )
                end
                publisher.math.set_math_font(
                    0,
                    instance,
                    script_instance or instance,
                    scriptscript_instance or instance
                )
                publisher.math.fontfamily_name = fontfamilyname
            else
                main.log("error", "Math: cannot resolve fontfamily to a font instance", "fontfamily", fontfamilyname)
            end
        else
            main.log("error", string.format("Math: fontfamily %q not found", fontfamilyname))
        end
    end

    -- The content of <Math> is always MathML, so both the <math> wrapper
    -- element and the MathML namespace are optional (the walker dispatches
    -- on local element names only). A single child element is used as the
    -- root directly, several children are treated as an implicit mrow.
    local children = {}
    for i = 1, #layoutxml do
        if type(layoutxml[i]) == "table" then
            children[#children + 1] = layoutxml[i]
        end
    end
    local mathml_root
    if #children == 1 then
        mathml_root = children[1]
    elseif #children > 1 then
        mathml_root = children
        mathml_root[".__local_name"] = "mrow"
    end
    if not mathml_root then
        main.log("error", "Math: no MathML content found", lineinfo(layoutxml))
        return nil
    end

    -- Splice into the surrounding paragraph the same way Sub / Sup do, so
    -- line breaking and baseline alignment go through the regular paragraph
    -- builder. `display` only selects the math style (more generous
    -- spacing, e.g. in fractions); positioning the formula on its own line
    -- is up to the surrounding paragraph.
    -- The strut and the fontfamily attribute give the line the same height
    -- as a text line of the paragraph font (a formula-only line would
    -- otherwise get no leading at all); a taller formula still extends the
    -- line. The paragraph options (font family for mtext, color) are only
    -- known while the paragraph is flattened, hence the formula is built in
    -- the callback.
    local p = publisher.par:new(nil, "math")
    p:append({
        flatten_callback = function(_, options)
            local nodes = publisher.math.mathml_to_hlist(
                mathml_root,
                display,
                { fontfamily = options.fontfamily, languagecode = options.languagecode }
            )
            if not nodes then
                return { objects = {} }
            end
            -- The boxes of the formula (fractions, radicals, limits) are
            -- marked so that the line height adjustment after the line
            -- break can make room for a deep denominator or a tall
            -- numerator (see do_linebreak in nodes.lua).
            for n in node.traverse(nodes) do
                if n.id == publisher.hlist_node or n.id == publisher.vlist_node then
                    publisher.attribute_helpers.setprop(n, "mathbox", true)
                end
            end
            local ff = options.fontfamily
            local fi = ff and publisher.fonts.lookup_fontfamily_number_instance[ff]
            if fi then
                nodes = publisher.nodes.add_rule(
                    nodes,
                    "head",
                    { height = 0.75 * fi.baselineskip, depth = 0.25 * fi.baselineskip, width = 0 },
                    "math strut"
                )
                publisher.attribute_helpers.set_attribute(nodes, "fontfamily", ff)
            end
            -- The color of the paragraph (or of an enclosing Span) applies to
            -- the formula as well. The formula gets an explicit color stack
            -- push/pop around its nodes instead of color attributes on the
            -- glyphs: the attribute handling at shipout expects text runs,
            -- not nested math boxes.
            if options.color and options.color ~= 1 then
                local colorname = colors_module.colortable[options.color]
                local colorentry = colorname and colors_module.colors[colorname]
                if colorentry then
                    local colstart = node.new("whatsit", "pdf_colorstack") --[[@as PdfColorstackWhatsitNode]]
                    colstart.data = colorentry.pdfstring
                    colstart.command = 1
                    colstart.stack = publisher.defaultcolorstack
                    local colstop = node.new("whatsit", "pdf_colorstack") --[[@as PdfColorstackWhatsitNode]]
                    colstop.data = ""
                    colstop.command = 2
                    colstop.stack = publisher.defaultcolorstack
                    nodes = node.insert_before(nodes, nodes, colstart)
                    node.insert_after(nodes, node.tail(nodes), colstop)
                end
            end
            return { objects = { nodes } }
        end,
    }, {})
    return p
end

-- Message
-- -------
-- Write a message to the terminal
---@param layoutxml table
---@param dataxml table
---@return any
function commands.message(layoutxml, dataxml)
    local selection = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "select", "string")
    local errcond = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "error", "boolean", false)
    local exitnow = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "exit", "boolean", false)
    local errorcode = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "errorcode", "number", 1)

    local contents
    if selection then
        local copysequence = dataxml.sequence
        local seq, msg = dataxml:eval(selection)
        if msg then
            main.log("error", msg, lineinfo(layoutxml))
            return
        end
        contents = publisher.xpath.string_value(seq)
        dataxml.sequence = copysequence
    else
        local tab = publisher.dispatch.dispatch(layoutxml, dataxml)
        contents = tab
    end

    if type(contents) == "table" then
        local ret = {}
        for i = 1, #contents do
            local eltname = publisher.xml_helpers.elementname(contents[i])
            local elementcontents = publisher.xml_helpers.element_contents(contents[i])
            if eltname == "Sequence" or eltname == "Value" then
                if type(elementcontents) == "table" then
                    for k, v in pairs(elementcontents) do
                        if type(v) == "boolean" then
                            elementcontents[k] = v and "True" or "False"
                        end
                    end
                    ret[#ret + 1] = table.concat(elementcontents)
                elseif type(elementcontents) == "string" then
                    ret[#ret + 1] = elementcontents
                elseif type(elementcontents) == "number" then
                    ret[#ret + 1] = tostring(elementcontents)
                elseif type(elementcontents) == "nil" then
                    -- ignore
                else
                    main.log("error", string.format("Message: unknown type in value: %q", type(elementcontents)))
                end
            elseif eltname == "Element" then
                ret[#ret + 1] = publisher.xml_helpers.xml_stringvalue(elementcontents)
            else
                main.log("error", string.format("Unknown element name in <Message> %q", tostring(eltname)))
            end
        end
        contents = table.concat(ret)
    end

    if errcond then
        main.log("error", contents or "", "errorcode", errorcode, "from", "message", lineinfo(layoutxml))
        if errorcode > publisher.errorcode then
            publisher.errorcode = errorcode
        end
    else
        main.log("message", contents or "", lineinfo(layoutxml))
    end

    if exitnow then
        main.log("info", "Stop processing on user request (Message exit)")
        -- Unwinds to publisher.dothings, which writes the pages processed so far.
        error(publisher.stop_request, 0)
    end
end

-- NextFrame
-- ---------
-- Switch to the next frame of the given positioning area.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.next_frame(layoutxml, dataxml)
    publisher.page_helpers.setup_page(nil, "commands#next_frame", dataxml)
    local areaname = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "area", "string")
    publisher.page_helpers.next_area(areaname, nil, dataxml, "cmd next_frame")
end

-- Next Row
-- --------
-- Go to the next row in the current area.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.next_row(layoutxml, dataxml)
    publisher.page_helpers.setup_page(nil, "commands#next_row", dataxml)
    local rownumber = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "row", "string")
    local areaname = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "area", "string")
    local rows = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "rows", "string")
    local tmp

    if rownumber ~= nil then
        tmp = tonumber(rownumber)
        if tmp == nil then
            main.log(
                "error",
                string.format("Cannot parse row in NextRow, number expected, but got %q", tostring(rownumber))
            )
            rownumber = nil
        else
            rownumber = tmp
        end
    end

    if rows ~= nil then
        tmp = tonumber(rows)
        if tmp == nil then
            main.log(
                "error",
                string.format("Cannot parse rows in NextRow, number expected, but got %q", tostring(rows))
            )
            rows = nil
        else
            rows = tmp
        end
    end

    rows = rows or 1
    areaname = areaname or publisher.default_area or publisher.default_areaname

    publisher.page_helpers.next_row(rownumber, areaname, rows, dataxml)
end

-- NewPage
-- -------
-- Create a new page. Run the hooks in AtPageShipout.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.new_page(layoutxml, dataxml)
    local pagetype = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "pagetype", "string")
    local skippagetype = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "skippagetype", "string")
    local openon = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "openon", "string")
    local force = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "force", "boolean")
    main.log(
        "warn",
        "NewPage is deprecated and will be removed in version 5.\nPlease use ClearPage instead.\nSee https://github.com/speedata/publisher/discussions/345 for details."
    )

    -- two new pages right after each other should insert a new page
    if publisher.skippages then
        publisher.skippages = nil
        publisher.page_helpers.new_page("new_page", dataxml)
    end
    local doubleopen = false
    if
        (openon == "right" and math.fmod(publisher.current_pagenumber, 2) == 1)
        or (openon == "left" and math.fmod(publisher.current_pagenumber, 2) == 0)
    then
        doubleopen = true
    end
    publisher.skippages = { skippagetype = skippagetype, pagetype = pagetype, doubleopen = doubleopen }
    if force then
        local thispage = publisher.pages[publisher.current_pagenumber]
        publisher.page_helpers.dothingsbeforeoutput(thispage, publisher.data)
        local n = node.vpack(thispage.pagebox)
        publisher.page_helpers.shipout(n, publisher.current_pagenumber)
        publisher.current_pagenumber = publisher.current_pagenumber + 1
    end
end

-- NoBreak
-- -------
-- Don't allow a line break of the contents. Reduce font size if necessary
---@param layoutxml table
---@param dataxml table
---@return any
function commands.nobreak(layoutxml, dataxml)
    local fontname = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "fontface", "string")
    local strategy = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "reduce", "string", "keeptogether")
    local shrinkfactor = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "factor", "string", 0.9)
    local text = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "text", "string")
    if fontname then
        main.log(
            "warn",
            "Nobreak/fontface is deprecated and will be removed in version 5. Please use fontfamily instead"
        )
    end
    local p = publisher.par:new(nil, "nobreak")
    local tab = publisher.dispatch.dispatch(layoutxml, dataxml)

    if strategy == "fontsize" then
        p:append(tab, {})
        p.flatten_callback = function(thiselt, options)
            local maxwidth
            maxwidth = dataxml.vars["__maxwidth"]
            local current_maxwidth =
                publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "maxwidth", "length_sp", maxwidth)

            local fam = options.fontfamily
            local fam_tbl = publisher.fonts.lookup_fontfamily_number_instance[fam]
            local strut
            strut = publisher.nodes.add_rule(
                nil,
                "head",
                { height = fam_tbl.baselineskip * 0.75, depth = fam_tbl.baselineskip * 0.25, width = 0 },
                "nobreak/fontsize"
            )
            local loops = 0
            local nl
            local maxloops = 10
            local tmppar
            repeat
                tmppar = publisher.par:new(nil, "nobreak(fontsize 1)")
                loops = loops + 1
                if loops > maxloops then
                    main.log("error", "Nobreak, giving up, too many loops", "maxloops", maxloops)
                    break
                end
                local thisoptions = publisher.utilities.copy_table_from_defaults(options)
                thisoptions.fontfamily = fam
                for _, j in ipairs(thiselt) do
                    local c = publisher.xml_helpers.element_contents(j)
                    tmppar:append(publisher.utilities.deepcopy(c), thisoptions)
                end
                tmppar:mknodelist(thisoptions, dataxml)
                if #tmppar.objects == 0 then
                    return tmppar
                end
                nl = node.copy_list(tmppar.objects[1])
                nl = node.hpack(nl)
                nl = node.insert_before(nl, nl, node.copy(strut))
                fam = publisher.fonts.clone_family(fam, { size = shrinkfactor })
                local wd = node.dimensions(nl)
            until wd <= current_maxwidth

            return tmppar
        end
        return p
    elseif strategy == "fontfit" then
        p:append(tab, {})
        p.flatten_callback = function(thiselt, options)
            local maxwidth
            maxwidth = dataxml.vars["__maxwidth"]
            local current_maxwidth =
                publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "maxwidth", "length_sp", maxwidth)
            local fam = options.fontfamily
            local fam_tbl = publisher.fonts.lookup_fontfamily_number_instance[fam]
            local strut
            strut = publisher.nodes.add_rule(
                nil,
                "head",
                { height = fam_tbl.baselineskip * 0.75, depth = fam_tbl.baselineskip * 0.25, width = 0 },
                "nobreak/fontfit"
            )
            local nl

            local tmppar
            for i = 1, 2 do
                tmppar = publisher.par:new(nil, "nobreak(fontfit " .. i .. ")")
                local thisoptions = publisher.utilities.copy_table_from_defaults(options)
                thisoptions.fontfamily = fam
                for _, j in ipairs(thiselt) do
                    local c = publisher.xml_helpers.element_contents(j)
                    tmppar:append(publisher.utilities.deepcopy(c), thisoptions)
                end
                tmppar:mknodelist(thisoptions, dataxml)
                if #tmppar.objects == 0 then
                    return tmppar
                end
                nl = node.copy_list(tmppar.objects[1])
                nl = node.hpack(nl)
                nl = node.insert_before(nl, nl, node.copy(strut))
                local factor = math.min(1, current_maxwidth / node.dimensions(nl))
                fam = publisher.fonts.clone_family(fam, { size = factor })
            end

            return tmppar
        end
        return p
    elseif strategy == "cut" then
        p:append(tab, {})
        p.flatten_callback = function(thiselt, options)
            local maxwidth
            maxwidth = dataxml.vars["__maxwidth"]
            local current_maxwidth =
                publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "maxwidth", "length_sp", maxwidth)

            local tmppar = publisher.par:new(nil, "cut")
            for _, j in ipairs(thiselt) do
                local c = publisher.xml_helpers.element_contents(j)
                tmppar:append(c, options)
            end
            tmppar:mknodelist(options, dataxml)
            local nl = tmppar.objects[1]
            local wd = node.dimensions(nl)
            if wd < current_maxwidth then
                return tmppar
            end
            local cuttextnodelist = publisher.nodes.mknodes(text, { fontfamily = options.fontfamily })
            cuttextnodelist = node.hpack(cuttextnodelist)

            local txtwd = node.dimensions(cuttextnodelist)

            local head = nl
            wd = 0
            while head and wd + txtwd <= current_maxwidth do
                head = head.next
                wd = node.dimensions(nl, head)
            end
            local tmpnl = node.copy_list(nl, head)
            node.insert_after(tmpnl, node.tail(tmpnl), cuttextnodelist)
            tmppar[1] = tmpnl
            tmppar.objects = { tmpnl }
            return tmppar
        end
        return p
    elseif strategy == "keeptogether" then
        p:append(tab, {})
        p.flatten_callback = function(thiselt, options)
            local tmppar = publisher.par:new(nil, "keeptogether")
            tmppar:append(thiselt)
            tmppar:mknodelist(options, dataxml)
            local nl = tmppar.objects[1]
            nl = node.kerning(nl)
            nl = publisher.nodes.hbkern(nl)
            local fam_tbl = publisher.fonts.lookup_fontfamily_number_instance[options.fontfamily]
            local lineheight = fam_tbl.baselineskip
            local strut = publisher.nodes.add_rule(
                nil,
                "head",
                { height = lineheight * 0.75, depth = lineheight * 0.25, width = 0 },
                "nobreak/keeptogether"
            )
            nl = node.hpack(nl)
            nl = node.insert_before(nl, nl, strut)
            tmppar.objects[1] = nl
            return tmppar
        end
        return p
    end
end

-- Lists (`<Ul>` and `<Ol>`)
-- -------------------------
-- Both commands share the code below. Every `<Li>` becomes a paragraph
-- with a label (the marker) to the left of the text, built with the same
-- `prepend` mechanism that `<Paragraph label-left="...">` and the HTML
-- lists use. Nested lists inside `<Li>` are typeset as separate
-- paragraphs that are indented by the width of all enclosing lists.

-- Accumulated left indent (sp) of the enclosing lists while the children
-- of a list are dispatched.
local list_indent_sp = 0
-- Number of enclosing `<Ul>` while the children are dispatched (selects the
-- default marker).
local ul_level = 0
local ul_default_markers = { "disc", "circle", "square" }

-- Remove the surrounding quotes of a CSS `content` string.
---@param str string
---@return string
local function css_content_string(str)
    return string.match(str, '^"(.*)"$') or string.match(str, "^'(.*)'$") or str
end

-- A filled square as list marker. It is drawn as a PDF literal, because
-- the square glyphs are missing in many fonts (including the default font).
---@param options table Label options (fontfamily, color and the PDF/UA structure fields).
---@return Node hbox
local function square_marker(options)
    local size = publisher.fonts.lookup_fontfamily_number_instance[options.fontfamily].size
    local side = size * 0.35
    local raise = size * 0.13
    local colorstring = colors_module.pdfstring_from_color(options.color or 1) or ""
    local n = node.new("whatsit", "pdf_literal")
    n.mode = 0
    n.data = string.format(
        "q %s 0 %g %g %g re f Q",
        colorstring,
        raise / publisher.factor,
        side / publisher.factor,
        side / publisher.factor
    )
    publisher.attribute_helpers.setprop(n, "origin", "list marker")
    if options.role then
        publisher.attribute_helpers.setprop(n, "role", options.role)
        publisher.attribute_helpers.setprop(n, "id", options.id)
        publisher.attribute_helpers.setprop(n, "parent", options.parent)
        publisher.attribute_helpers.setprop(n, "rolecounter", options.rolecounter)
        publisher.attribute_helpers.setprop(n, "structchain", options.structchain)
    end
    -- the literal has no dimensions, the kern reserves the space
    local k = node.new("kern")
    k.kern = math.floor(side)
    n.next = k
    k.prev = n
    local hbox = node.hpack(n)
    hbox.height = math.floor(raise + side)
    hbox.depth = 0
    return hbox
end

-- The /ListNumbering values (PDF 1.7, table 347) for the marker styles.
-- Other markers are arbitrary text, which is "None".
local listnumbering_names = {
    decimal = "Decimal",
    ["decimal-leading-zero"] = "Decimal",
    ["lower-roman"] = "LowerRoman",
    ["upper-roman"] = "UpperRoman",
    ["lower-alpha"] = "LowerAlpha",
    ["upper-alpha"] = "UpperAlpha",
    disc = "Disc",
    circle = "Circle",
    square = "Square",
    none = "None",
    ["1"] = "Decimal",
    a = "LowerAlpha",
    A = "UpperAlpha",
    i = "LowerRoman",
    I = "UpperRoman",
}

-- Common implementation of `<Ul>` and `<Ol>`.
---@param layoutxml table
---@param dataxml table
---@param kind "ul"|"ol"
---@return Par[] paragraphs One paragraph per list item, followed by the paragraphs of nested lists.
local function list_common(layoutxml, dataxml, kind)
    local read_attribute = publisher.attribute_helpers.read_attribute
    local cmdname = kind == "ul" and "Ul" or "Ol"
    local colorname = read_attribute(layoutxml, dataxml, "color", "string")
    local fontfamilyname = read_attribute(layoutxml, dataxml, "fontfamily", "string")
    local labelalign = read_attribute(layoutxml, dataxml, "label-align", "string")
    local labeldistance = read_attribute(layoutxml, dataxml, "label-distance", "width_sp")
    local labelwidth = read_attribute(layoutxml, dataxml, "label-width", "width_sp")
    local marker = read_attribute(layoutxml, dataxml, "marker", "string")
    local paddingleft = read_attribute(layoutxml, dataxml, "padding-left", "width_sp")
    local textformatname = read_attribute(layoutxml, dataxml, "textformat", "string")
    local start = 1
    if kind == "ol" then
        start = read_attribute(layoutxml, dataxml, "start", "number") or 1
    end

    -- CSS: rules for ul / ol and for the marker (li::marker). Attributes
    -- take precedence over CSS, CSS over the built-in defaults.
    local css_rules, css_important = publisher.css:rules()
    local marker_rules, marker_important = publisher.css:rules("marker", "li")

    local fontfamily
    if fontfamilyname then
        fontfamily = publisher.fonts.lookup_fontfamily_name_number[fontfamilyname]
        if fontfamily == nil then
            main.log("error", string.format("Fontfamily %q not found.", fontfamilyname))
            fontfamily = 0
        end
        publisher.current_fontfamily = fontfamily
    end
    -- The label always needs a font family, the text inherits its font from
    -- the surrounding text block unless fontfamily is given.
    local labelfontfamily = fontfamily or publisher.fonts.lookup_fontfamily_name_number["text"]

    local colorindex =
        colors_module.get_colorindex_from_name(publisher.css.pick(css_rules, css_important, "color", colorname))
    local markercolorindex = colors_module.get_colorindex_from_name(marker_rules.color) or colorindex

    local textformat
    if textformatname then
        textformat = publisher.textformats[textformatname]
        if not textformat then
            main.log("error", string.format("%s: textformat %q unknown", cmdname, textformatname))
        end
    end

    -- !important declarations take precedence over the marker attribute
    if marker_important.content then
        marker = css_content_string(marker_rules.content)
    elseif css_important["list-style-type"] then
        marker = css_rules["list-style-type"]
    elseif marker == nil then
        if marker_rules.content then
            marker = css_content_string(marker_rules.content)
        else
            marker = css_rules["list-style-type"]
        end
    end
    -- oltype is the HTML style type attribute (1, a, A, i, I)
    local oltype
    if kind == "ol" then
        marker = marker or "decimal"
        if string.match(marker, "^[1aAiI]$") then
            oltype = marker
            marker = nil
        end
    else
        marker = marker or ul_default_markers[ul_level % #ul_default_markers + 1]
    end

    local position = css_rules["list-style-position"] or "outside"
    labelwidth = labelwidth or tex.sp("5mm")
    labelalign = labelalign or "right"
    if labeldistance == nil or marker_important["padding-right"] then
        if marker_rules["padding-right"] then
            labeldistance = tex.sp(marker_rules["padding-right"])
        else
            labeldistance = tex.sp("4pt")
        end
    end
    if paddingleft == nil or css_important["padding-left"] then
        if css_rules["padding-left"] then
            paddingleft = tex.sp(css_rules["padding-left"])
        else
            paddingleft = 0
        end
    end

    -- PDF/UA: the list is an L structure element, every item an LI with
    -- Lbl (marker) and LBody (text). The L, LI and LBody elements have no
    -- nodes of their own, they are created at shipout from the structchain
    -- property (see publisher.find_role_attributes).
    local pdf_ua = publisher.options.format == "PDF/UA"
    local outer_chain = list_struct_chain
    local l_id, role_li, role_lbl, role_lbody
    if pdf_ua then
        role_li = publisher.structure_tree.get_rolenum("LI")
        role_lbl = publisher.structure_tree.get_rolenum("Lbl")
        role_lbody = publisher.structure_tree.get_rolenum("LBody")
        publisher.rolecounter = publisher.rolecounter + 1
        l_id = "L_" .. publisher.rolecounter
        -- A list that is not nested gets the parent of the box it ends up
        -- in (for example a table cell), "" marks inheritance.
        local parentid = outer_chain and outer_chain[#outer_chain].id or ""
        list_struct_chain = chain_with(outer_chain, {
            id = l_id,
            role = "L",
            parentid = parentid,
            listnumbering = listnumbering_names[oltype or marker] or "None",
        })
    end
    local list_chain = list_struct_chain

    -- Nested lists (dispatched below) start at the text position of this list.
    local outer_indent = list_indent_sp
    local text_indent = outer_indent + paddingleft
    if position ~= "inside" then
        text_indent = text_indent + labelwidth
    end
    list_indent_sp = text_indent
    if kind == "ul" then
        ul_level = ul_level + 1
    end
    local tab = publisher.dispatch.dispatch(layoutxml, dataxml)
    if kind == "ul" then
        ul_level = ul_level - 1
    end
    list_indent_sp = outer_indent
    list_struct_chain = outer_chain

    local styles = { ["list-style-type"] = marker, listlevel = 1 }
    local ret = {}
    local counter = start - 1
    for _, j in ipairs(tab) do
        local contents = publisher.xml_helpers.element_contents(j)
        counter = counter + 1
        local a = publisher.par:new(nil, kind)
        a.padding_left = text_indent
        a.textformat = textformat
        local labeloptions = { fontfamily = labelfontfamily, color = markercolorindex }
        local textoptions = { fontfamily = fontfamily, color = colorindex }
        if pdf_ua then
            local struct_li
            if type(contents) == "table" then
                struct_li = contents.struct_li
            end
            if not struct_li then
                -- not created by <Li>
                publisher.rolecounter = publisher.rolecounter + 1
                local li_counter = publisher.rolecounter
                publisher.rolecounter = publisher.rolecounter + 1
                struct_li = {
                    li_id = "LI_" .. li_counter,
                    li_counter = li_counter,
                    lbody_id = "LBody_" .. publisher.rolecounter,
                    lbody_counter = publisher.rolecounter,
                }
            end
            a.role = role_li
            a.parent = l_id
            a.id = struct_li.li_id
            a.rolecounter = struct_li.li_counter
            a.structchain = list_chain
            local item_chain = chain_with(list_chain, { id = struct_li.li_id, role = "LI", parentid = l_id })
            publisher.rolecounter = publisher.rolecounter + 1
            labeloptions.role = role_lbl
            labeloptions.rolecounter = publisher.rolecounter
            labeloptions.id = "Lbl_" .. publisher.rolecounter
            labeloptions.parent = struct_li.li_id
            labeloptions.structchain = item_chain
            textoptions.role = role_lbody
            textoptions.rolecounter = struct_li.lbody_counter
            textoptions.parent = struct_li.li_id
            -- the LBody is created from the chain, so that nested lists find it
            textoptions.structchain =
                chain_with(item_chain, { id = struct_li.lbody_id, role = "LBody", parentid = struct_li.li_id })
        end
        local label
        if marker == "square" then
            label = square_marker(labeloptions)
        else
            label = html_lists.resolve_list_style_type(styles, { counter }, oltype, dataxml)
        end
        if label ~= "" then
            if position == "inside" then
                local insideoptions = {}
                for k, v in pairs(labeloptions) do
                    insideoptions[k] = v
                end
                insideoptions.fontfamily = fontfamily
                a:append(label, insideoptions)
                a:append(" ", insideoptions)
            else
                a:prepend({ label, labelwidth, labeloptions, labeldistance, labelalign })
            end
        end
        a:append(contents, textoptions)
        ret[#ret + 1] = a
        if type(contents) == "table" and contents.sublists then
            for _, sub in ipairs(contents.sublists) do
                ret[#ret + 1] = sub
            end
        end
    end
    return ret
end

-- Ordered list (`<Ol>`)
-- ------------------
-- A list with numbers
---@param layoutxml table
---@param dataxml table
---@return any
function commands.ol(layoutxml, dataxml)
    return list_common(layoutxml, dataxml, "ol")
end

-- Options
-- -------
-- This is a top-level element in the layout definition file. It saves the options such as `trim` and `mainlanguage`.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.options(layoutxml, dataxml)
    -- deprecated:
    publisher.options.showhyphenation =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "show-hyphenation", "boolean")
    publisher.options.tablerulefix = publisher.attribute_helpers.read_attribute(
        layoutxml,
        dataxml,
        "tablerulefix",
        "boolean",
        publisher.options.tablerulefix
    )
    local showgrid = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "show-grid", "boolean")
    local showgridallocation =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "show-gridallocation", "boolean")
    local trace = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "trace", "boolean")

    if publisher.options.interaction == nil then
        publisher.options.interaction = true
    end

    if showgrid ~= nil then
        publisher.options.showgrid = showgrid
    end
    if showgridallocation ~= nil then
        publisher.options.showgridallocation = showgridallocation
    end
    if trace ~= nil then
        publisher.options.trace = trace
    end

    publisher.options.background = publisher.attribute_helpers.read_attribute(
        layoutxml,
        dataxml,
        "background-color",
        "string",
        publisher.options.background
    )
    publisher.options.cutmarks = publisher.attribute_helpers.read_attribute(
        layoutxml,
        dataxml,
        "cutmarks",
        "boolean",
        publisher.options.cutmarks
    )
    publisher.options.trimmarks = publisher.attribute_helpers.read_attribute(
        layoutxml,
        dataxml,
        "trimmarks",
        "boolean",
        publisher.options.trimmarks
    )
    publisher.options.trimmarks = publisher.attribute_helpers.read_attribute(
        layoutxml,
        dataxml,
        "bleedmarks",
        "boolean",
        publisher.options.trimmarks
    )
    local num = publisher.attribute_helpers.read_attribute(
        layoutxml,
        dataxml,
        "startpage",
        "number",
        publisher.options.startpage
    )
    local startpage = tonumber(num)
    if startpage then
        publisher.options.startpage = startpage
        publisher.current_pagenumber = startpage
        main.log("info", string.format("Set page number to %d", startpage))
    end

    -- The requested number of runs is reported to the sp binary via the
    -- status file at the end of the run (see splib.teardown()).
    local runs = tonumber(publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "runs", "number"))
    if runs then
        publisher.options.runs = runs
    end

    publisher.options.fontstretch = publisher.attribute_helpers.read_attribute(
        layoutxml,
        dataxml,
        "fontstretch",
        "number",
        publisher.options.fontstretch
    )
    publisher.options.fontshrink = publisher.attribute_helpers.read_attribute(
        layoutxml,
        dataxml,
        "fontshrink",
        "number",
        publisher.options.fontshrink
    )
    publisher.options.fontstep =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "fontstep", "number", publisher.options.fontstep)
    local fontexpansion = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "fontexpansion", "string")
    if fontexpansion ~= nil then
        if fontexpansion == "yes" then
            tex.adjustspacing = 2
        elseif fontexpansion == "some" then
            tex.adjustspacing = 1
        else
            tex.adjustspacing = 0
        end
    end
    publisher.options.trim =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "trim", "length", publisher.options.trim)
    publisher.options.trim =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "bleed", "length", publisher.options.trim)
    publisher.options.ignoreeol = publisher.attribute_helpers.read_attribute(
        layoutxml,
        dataxml,
        "ignoreeol",
        "boolean",
        publisher.options.ignoreeol
    )
    publisher.options.resetmarks = publisher.attribute_helpers.read_attribute(
        layoutxml,
        dataxml,
        "resetmarks",
        "boolean",
        publisher.options.resetmarks or false
    )
    publisher.options.colorprofile = publisher.attribute_helpers.read_attribute(
        layoutxml,
        dataxml,
        "colorprofile",
        "string",
        publisher.options.colorprofile
    )
    publisher.options.crop = publisher.attribute_helpers.read_attribute(
        layoutxml,
        dataxml,
        "crop",
        "booleanorlength",
        publisher.options.crop or false
    )
    local randomseed = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "randomseed", "number")
    local reportmissingglyphs =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "reportmissingglyphs", "string")
    publisher.options.interaction = publisher.attribute_helpers.read_attribute(
        layoutxml,
        dataxml,
        "interaction",
        "boolean",
        publisher.options.interaction
    )
    local overfullline = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "overfull-line", "string")
    local imagenotfound = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "imagenotfound", "string")
    publisher.options.mpcolorwarning = publisher.attribute_helpers.read_attribute(
        layoutxml,
        dataxml,
        "mpcolorwarning",
        "boolean",
        publisher.options.mpcolorwarning
    )
    local mainlanguage = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "mainlanguage", "string", "")
    local default_area = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "defaultarea", "string")
    local markdownextensions =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "markdown-extensions", "string")
    if markdownextensions then
        splib.markdownextensions = string.explode(markdownextensions, ",")
    end

    if default_area then
        publisher.default_area = default_area
    end

    if imagenotfound == "warning" or imagenotfound == "error" then
        publisher.options.imagenotfounderror = (imagenotfound == "error")
    end

    if overfullline == "warning" or overfullline == "error" then
        publisher.options.overfulllineerror = (overfullline == "error")
    elseif overfullline == "ignore" then
        publisher.options.overfulllineerror = nil
    end

    if mainlanguage ~= "" then
        publisher.language.set_mainlanguage(mainlanguage)
    end
    if publisher.options.trim then
        dataxml.vars["_bleed"] = publisher.options.trim
        publisher.options.trim = tex.sp(publisher.options.trim)
    end
    if randomseed then
        local uuid = require("uuid")
        uuid.randomseed(randomseed)
    end
    publisher.options.html =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "html", "string", publisher.options.html)

    if reportmissingglyphs == true or reportmissingglyphs == "yes" then
        publisher.options.reportmissingglyphs = true
    elseif reportmissingglyphs == false or reportmissingglyphs == "no" then
        publisher.options.reportmissingglyphs = false
    elseif reportmissingglyphs == "warning" then
        publisher.options.reportmissingglyphs = "warning"
    end

    local ns = publisher.attribute_helpers.read_attribute(
        layoutxml,
        dataxml,
        "namespaces",
        "string",
        publisher.options.namespaces
    )
    if ns == "lax" then
        publisher.xpath.ignoreNS = true
    elseif ns == "strict" then
        publisher.xpath.ignoreNS = false
    end
    publisher.options.namespaces = ns
end

-- Output
-- ------
-- This command is able to produce multi-area contents by pulling from the underlying command.
-- That means the children (currently only `<Text>`) must implement a function called `pull()`
-- taking two arguments: 1) parameters, 2) state. Parameters is a table with the following layout:
--
--     parameters = {
--         area = area,
--         maxheight = maxht,
--         width = wd,
--         balance = true/false,
--         current_grid = current_grid,
--         allocate = allocate,
--     }
-- The state is just a table that is empty in the beginning and re-passed into `pull()`
-- every time there is output left over.
--
-- The function `pull()` must return three values:
--
--  1. `obj`: The vbox that should be placed in the pdf at the current position
--  1. `state`: The table that is passed to the next iteration of `pull()`
--  1. `more_to_follow`: boolean which indicates that there is output left for the next area
---@param layoutxml table
---@param dataxml table
---@return any
function commands.output(layoutxml, dataxml)
    publisher.page_helpers.setup_page(nil, "commands#output", dataxml)
    local area = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "area", "string")
    local allocate = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "allocate", "string", "yes")
    local row = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "row", "number")
    local balance = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "balance", "boolean", false)
    local valignlast = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "valign-last", "string")
    local width = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "width", "length_sp")
    local lastpaddingbottommax =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "last-padding-bottom-max", "length_sp")

    local maxwidth = width or publisher.current_grid:width_sp(publisher.current_grid:number_of_columns(area))
    local maxheight = publisher.current_grid:height_sp(publisher.current_grid:number_of_rows(area))
    local current_maxwidth
    current_maxwidth = dataxml.vars["__maxwidth"]
    dataxml.vars["__maxwidth"] = maxwidth
    dataxml.vars["__maxheight"] = maxheight

    local tab = publisher.dispatch.dispatch(layoutxml, dataxml)
    area = area or publisher.default_area or publisher.default_areaname
    local last_area
    last_area = dataxml.vars["__area"]
    dataxml.vars["__area"] = area
    publisher.page_helpers.next_row(row, area, 0, dataxml)

    local tosplit
    if balance then
        tosplit = publisher.current_grid:number_of_frames(area)
    else
        tosplit = 1
    end

    local current_grid

    local state
    for i = 1, #tab do
        local contents = publisher.xml_helpers.element_contents(tab[i])
        local eltname = publisher.xml_helpers.elementname(tab[i])

        -- Check if this is HTML content that should use direct output
        if eltname == "HTML" and contents.is_html_content and contents.output_direct then
            -- Use direct HTML output mechanism for precise positioning
            publisher.page_helpers.setup_page(nil, "commands#output html direct", dataxml)
            current_grid = assert(publisher.current_grid)
            local current_row = current_grid:current_row(area)

            -- Calculate starting Y position in sp
            local start_y_sp = current_grid.margin_top + current_grid.extra_margin
            if current_row > 1 then
                start_y_sp = start_y_sp + current_grid:height_sp(current_row - 1)
            end

            -- Calculate page height for overflow detection
            local page_height_sp = current_grid.margin_top
                + current_grid.extra_margin
                + current_grid:height_sp(current_grid:number_of_rows(area))

            local page_has_content = (current_row > 1)

            while true do
                local result = contents.output_direct({
                    area = area,
                    width = maxwidth,
                    current_grid = current_grid,
                    allocate = allocate,
                    start_y_sp = start_y_sp,
                    page_height_sp = page_height_sp,
                    page_has_content = page_has_content,
                }, dataxml)

                if result.done then
                    -- All HTML output complete, update grid position
                    local final_row = current_grid:height_in_gridcells_sp(
                        result.final_y_sp - current_grid.margin_top - current_grid.extra_margin
                    ) + 1
                    current_grid:set_current_row(final_row, area)
                    break
                elseif result.need_new_page then
                    -- Go to next page and continue
                    publisher.page_helpers.next_area(area, nil, dataxml, "output html direct new page")
                    publisher.page_helpers.setup_page(nil, "commands#output html direct newpage", dataxml)
                    current_grid = assert(publisher.current_grid)
                    start_y_sp = current_grid.margin_top + current_grid.extra_margin
                    page_height_sp = current_grid.margin_top
                        + current_grid.extra_margin
                        + current_grid:height_sp(current_grid:number_of_rows(area))
                    page_has_content = false
                else
                    break
                end
            end
        else
            -- Original pull-based mechanism for non-HTML content

            local parameters
            local more_to_follow
            local obj
            local maxht, firstrow, nextfreerow
            local objcount = 0
            -- We call pull so long as it is needed. Say we have enough
            -- material for three pages (areas), we call pull three times.
            -- So pull()'s duty is to assemble enough material for that area.
            -- pull needs to know the width and the height of the area.
            --
            -- Currently only the command Text implements pull.
            while true do
                objcount = objcount + 1
                publisher.page_helpers.setup_page(nil, "commands#output", dataxml)
                maxht, firstrow, nextfreerow = publisher.page_helpers.get_remaining_height(area, allocate)
                current_grid = assert(publisher.current_grid)
                parameters = {
                    area = area,
                    maxheight = maxht,
                    width = maxwidth,
                    current_grid = current_grid,
                    allocate = allocate,
                }
                if current_grid:framenumber(area) == 1 then
                    parameters.balance = tosplit
                else
                    parameters.balance = 1
                end
                parameters.valignlast = valignlast
                parameters.lastpaddingbottommax = lastpaddingbottommax

                obj, state, more_to_follow = contents.pull(parameters, state)
                if not more_to_follow then
                    nextfreerow = nil
                end
                if obj == nil then
                    break
                elseif state.split then
                    local obj1 = obj
                    local obj2 = state.split
                    publisher.page_helpers.output_at({
                        nodelist = obj1,
                        x = 1,
                        y = firstrow,
                        allocate = true,
                        area = area,
                    })
                    publisher.page_helpers.next_area(area, nil, dataxml, "output split")
                    publisher.page_helpers.output_at({
                        nodelist = obj2,
                        x = 1,
                        y = firstrow,
                        allocate = true,
                        area = area,
                    })
                    current_grid:set_framenumber(area, 1)
                else
                    local ht = current_grid:height_in_gridcells_sp(obj.height)
                    publisher.page_helpers.output_at({
                        nodelist = obj,
                        x = 1,
                        y = firstrow,
                        allocate = true,
                        area = area,
                    })
                    -- We don't need to go to the next page when we are at the end
                    if nextfreerow then
                        if nextfreerow <= firstrow then
                            nextfreerow = firstrow + 1
                        end
                        publisher.page_helpers.next_row(nextfreerow, area, 0, dataxml)
                    else
                        if more_to_follow then
                            -- When a page break is impossible (inside AtPageCreation or
                            -- AtPageShipout), next_area() cannot advance past the last
                            -- frame of the area. Without this check the loop would run
                            -- forever: vsplit gets a full area (maxheight 0), consumes
                            -- nothing and returns a fresh empty box each round, so the
                            -- loop detection in pull() never sees the same object twice.
                            if
                                publisher.pagebreak_impossible
                                and current_grid:framenumber(area) >= current_grid:number_of_frames(area)
                            then
                                main.log(
                                    "error",
                                    string.format(
                                        "Output: the contents does not fit into the area %q and a page break is not possible here (AtPageCreation/AtPageShipout). The remaining text is discarded.",
                                        area
                                    )
                                )
                                break
                            end
                            publisher.page_helpers.next_area(area, nil, dataxml, "output (2)")
                        else
                            -- We need to go down a bit to ensure that the next
                            -- current row for allocation detection is not
                            -- at the last position. See bug #89
                            current_grid:set_current_row(firstrow + ht, area)
                        end
                    end
                end
            end
        end -- end of else (pull-based mechanism)
    end
    -- reset the current maxwidth
    dataxml.vars["__maxwidth"] = current_maxwidth
    _, row, _ = publisher.page_helpers.get_remaining_height(area, allocate)
    current_grid = assert(publisher.current_grid)
    current_grid:set_current_row(row, area)
    dataxml.vars["__area"] = last_area
end

-- Overlay
-- -------
-- Stacks things (like images, barcode, etc) on top of each other
---@param layoutxml table
---@param dataxml table
---@return any
function commands.overlay(layoutxml, dataxml)
    local tab = publisher.dispatch.dispatch(layoutxml, dataxml)
    local box
    local ti
    for i = 1, #tab do
        ti = tab[i].contents
        if i == 1 then
            if publisher.xml_helpers.elementname(tab[i]) == "Image" then
                box = ti[1]
            else
                box = ti
            end
        else
            box = publisher.drawing.montage(box, ti.contents, ti.x, ti.y)
        end
    end
    return box
end

-- Parses a page box attribute of the form "x y width height" (four lengths,
-- x/y measured from the top left corner of the page). Returns nil on error.
---@param value string?
---@param attributename string
---@return {x: integer, y: integer, width: integer, height: integer}?
local function parse_pagebox(value, attributename)
    if value == nil then
        return nil
    end
    local lengths = {}
    for len in string.gmatch(value, "%S+") do
        lengths[#lengths + 1] = len
    end
    local ok, x, y, wd, ht
    if #lengths == 4 then
        ok, x, y, wd, ht = pcall(function()
            return tex.sp(lengths[1]), tex.sp(lengths[2]), tex.sp(lengths[3]), tex.sp(lengths[4])
        end)
    end
    if not ok then
        main.log(
            "error",
            string.format("Pageformat: %s must be four lengths “x y width height”, got %q", attributename, value)
        )
        return nil
    end
    return { x = x, y = y, width = wd, height = ht }
end

-- PageFormat
-- ----------
-- Set the dimensions of the page.
---@param layoutxml table
---@param dataxml table
---@param _options? table
---@return any
function commands.page_format(layoutxml, dataxml, _options)
    local width = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "width", "length")
    local height = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "height", "length")
    local trimbox = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "trimbox", "string")
    local bleedbox = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "bleedbox", "string")

    local wd_sp = tex.sp(width)
    local ht_sp = tex.sp(height)
    if wd_sp == nil or ht_sp == nil then
        main.log("error", "PageFormat: could not parse width or height", lineinfo(layoutxml))
        return
    end
    dataxml.vars["_pagewidth"] = width
    dataxml.vars["_pageheight"] = height
    publisher.page_helpers.set_pageformat(wd_sp, ht_sp)
    publisher.options.default_pagewidth = wd_sp
    publisher.options.default_pageheight = ht_sp
    publisher.options.trimbox = parse_pagebox(trimbox, "trimbox")
    publisher.options.bleedbox = parse_pagebox(bleedbox, "bleedbox")
end

-- PageType
-- --------
-- This command should be probably called master page or something similar.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.pagetype(layoutxml, dataxml)
    local columnordering = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "columnordering", "string")
    local test = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "test", "string")
    local pagetypename = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "name", "string")
    local part = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "part", "string")
    local backgroundcolor = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "background-color", "string")

    local width = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "width", "length")
    local height = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "height", "length")

    local tmp_tab = {
        layoutxml = layoutxml,
        width = width,
        height = height,
        columnordering = columnordering,
        part = part,
        backgroundcolor = backgroundcolor,
    }
    -- evaluate the default color for this page later on, so we can set it dynamically (XPath)

    local tab = publisher.dispatch.dispatch(layoutxml, dataxml)

    for _, j in ipairs(tab) do
        local eltname = publisher.xml_helpers.elementname(j)
        if
            eltname == "Margin"
            or eltname == "AtPageShipout"
            or eltname == "AtPageCreation"
            or eltname == "Grid"
            or eltname == "PositioningArea"
        then
            tmp_tab[#tmp_tab + 1] = j
        else
            main.log("info", "Element in “Pagetype” unknown", "name", tostring(eltname), lineinfo(layoutxml))
            tmp_tab[#tmp_tab + 1] = j
        end
    end
    publisher.masterpages[#publisher.masterpages + 1] =
        { is_pagetype = test, res = tmp_tab, name = pagetypename, ns = layoutxml[".__ns"] }
end

-- Paragraph
-- ---------
-- A paragraph is just a bunch of text that is not yet typeset.
-- It can have a font face, color,... but these can be also given
-- On the surrounding element (`Textblock`).
---@param layoutxml table
---@param dataxml table
---@return any
function commands.paragraph(layoutxml, dataxml)
    local allowbreak = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "allowbreak", "string")
    local bidi = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "bidi", "boolean")
    local colorname = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "color", "string")
    local actualtext = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "actualtext", "string")
    local direction = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "direction", "string")
    local fontname = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "fontface", "string")
    local fontfamilyname =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "fontfamily", "string", fontname)
    local fontoutline = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "font-outline", "width_sp")
    local html = publisher.attribute_helpers.read_attribute(
        layoutxml,
        dataxml,
        "html",
        "string",
        publisher.options.html or "all"
    )
    local language_name = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "language", "string")
    local labelleft = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "label-left", "string")
    local labelleftwidth =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "label-left-width", "width_sp")
    local labelleftalign = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "label-left-align", "string")
    local labelleftdistance =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "label-left-distance", "width_sp")
    local paddingleft = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "padding-left", "width_sp")
    local paddingright = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "padding-right", "width_sp")
    local role = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "role", "string")
    local parent = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "parent", "string")
    local structpos = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "structpos", "string", "cur")
    local textformat = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "textformat", "string")
    if fontname then
        main.log(
            "warn",
            "Paragraph/fontface is deprecated and will be removed in version 5. Please use fontfamily instead"
        )
    end
    if textformat and not publisher.textformats[textformat] then
        main.log("error", string.format("Paragraph: textformat %q unknown", tostring(textformat)))
    end
    if direction and not (direction == "ltr" or direction == "rtl") then
        if direction ~= "" then
            main.log("warn", "direction must be 'ltr' or 'rtl', ignoring direction")
        end
        direction = nil
    end
    local fontfamily
    if fontfamilyname then
        fontfamily = publisher.fonts.lookup_fontfamily_name_number[fontfamilyname]
        if fontfamily == nil then
            main.log("error", string.format("Fontfamily %q not found.", fontfamilyname))
            fontfamily = 0
        end
        publisher.current_fontfamily = fontfamily
    else
        fontfamily = nil
    end
    -- CSS: values in `css` take precedence over the attributes (see css.lua)
    local css = publisher.css:style({
        color = colorname ~= nil,
        fontfamily = fontfamilyname ~= nil,
        textformat = textformat ~= nil,
    })
    if next(css) then
        local base = fontfamily or publisher.current_fontfamily
        local cssfontfamily = publisher.cssstyle.fontfamily(css, base)
        -- An inherited font must be set explicitly: in a table cell it may
        -- differ from the font of the table that is used otherwise.
        if cssfontfamily ~= base or css["font-family"] or css["font-size"] or css["line-height"] then
            fontfamily = cssfontfamily
        end
    end
    local colorindex = colors_module.get_colorindex_from_name(colorname)
    local languagecode
    if language_name then
        languagecode = publisher.language.get_languagecode(language_name)
    else
        languagecode = publisher.current_languagecode or publisher.defaultlanguage
    end

    local fontoutlinewidth
    if fontoutline then
        fontoutlinewidth = fontoutline
    end
    if role and not parent then
        parent = "doc"
    end

    local params = {
        allowbreak = allowbreak,
        bidi = bidi,
        color = colorindex,
        direction = direction,
        fontfamily = fontfamily,
        fontoutlinewidth = fontoutlinewidth,
        html = html,
        labelleft = labelleft,
        labelleftalign = labelleftalign,
        labelleftdistance = labelleftdistance,
        labelleftwidth = labelleftwidth,
        languagecode = languagecode,
        padding_left = paddingleft,
        padding_right = paddingright,
        textformat = publisher.textformats[textformat],
    }
    publisher.cssstyle.paragraph_options(css, params)

    if publisher.options.format == "PDF/UA" then
        publisher.rolecounter = publisher.rolecounter + 1
        params.rolecounter = publisher.rolecounter
        -- A paragraph without a role is a P. The role must be known before
        -- the contents are appended, otherwise the text stays untagged.
        params.role = publisher.structure_tree.get_rolenum(role or "P")
        params.parent = parent
        if list_struct_chain and not parent then
            -- inside <Li>: the paragraph belongs to the LBody of the list item
            params.parent = list_struct_chain[#list_struct_chain].id
            params.structchain = list_struct_chain
        end
        params.structpos = structpos
        params.actualtext = actualtext
    end

    -- Spans inside compare their language with the paragraph's
    local save_element_languagecode = publisher.current_element_languagecode
    publisher.current_element_languagecode = languagecode
    local tab = publisher.dispatch.dispatch(layoutxml, dataxml)
    publisher.current_element_languagecode = save_element_languagecode
    local p = publisher.par:new(nil, "commands.paragraph")
    p.fontfamily = fontfamily
    p.html = html
    p.css_textformat = publisher.cssstyle.textformat_fields(css, publisher.cssstyle.fontsize_of(fontfamily))
    -- HTML content is rendered later, it inherits the custom properties
    -- of the commands around the paragraph
    p.css_varchain = publisher.css:varchain()
    -- A paragraph without content behaves like a paragraph with a single
    -- non breaking space and creates an empty line. This applies to a
    -- literally empty <Paragraph></Paragraph> as well as to child elements
    -- (Value, ForAll, Switch, ...) that produce no output at runtime.
    local function is_empty_contents(contents)
        if contents == nil or contents == "" then
            return true
        end
        if type(contents) ~= "table" then
            return false
        end
        if next(contents) == nil then
            return true
        end
        -- a sequence that contains only empty strings
        for k, v in pairs(contents) do
            if type(k) ~= "number" or v ~= "" then
                return false
            end
        end
        return true
    end
    local has_contents = false
    for i = 1, #tab do
        if not is_empty_contents(tab[i].contents) then
            has_contents = true
            break
        end
    end
    if not has_contents then
        tab = { { elementname = "Value", contents = " " } } -- U+00A0, non breaking space
    end

    -- Adjust vertically aligned inline elements (Image, Box).
    -- top:     all tops aligned, baseline at bottom of tallest element
    -- middle:  all centers aligned, baseline at center of tallest element
    -- hanging: top on baseline, element hangs below (per-element, no group logic)
    -- bottom:  bottom of element at bottom of line box (baseline - font descender)
    local function get_valign_box(tab_entry)
        local eltname = publisher.xml_helpers.elementname(tab_entry)
        if eltname == "Image" then
            return publisher.xml_helpers.element_contents(tab_entry)[1]
        elseif eltname == "Box" then
            return publisher.xml_helpers.element_contents(tab_entry)
        end
        return nil
    end

    local max_top_height = 0
    local max_mid_height = 0
    for i = 1, #tab do
        local box = get_valign_box(tab[i])
        if box then
            local va = publisher.attribute_helpers.getprop(box, "vertical-align")
            if va then
                local h = box.height + box.depth
                if va == "top" and h > max_top_height then
                    max_top_height = h
                elseif va == "middle" and h > max_mid_height then
                    max_mid_height = h
                end
            end
        end
    end

    -- Get font descender for vertical-align="bottom"
    local font_descender = 0
    local fi = publisher.fonts.lookup_fontfamily_number_instance[fontfamily or publisher.current_fontfamily]
    if fi then
        local f = publisher.fonts.used_fonts[fi.normal]
        if f and f.size then
            font_descender = math.floor(f.size * 0.25)
        end
    end

    for i = 1, #tab do
        local box = get_valign_box(tab[i])
        if box then
            local va = publisher.attribute_helpers.getprop(box, "vertical-align")
            if va then
                local h = box.height + box.depth
                if va == "top" and max_top_height > 0 then
                    box.height = max_top_height
                    box.depth = 0
                elseif va == "middle" and max_mid_height > 0 then
                    local half_max = math.floor(max_mid_height / 2)
                    box.height = half_max + math.floor(h / 2)
                    box.depth = 0
                elseif va == "hanging" then
                    box.depth = h
                    box.height = 0
                elseif va == "bottom" and font_descender > 0 then
                    box.height = h - font_descender
                    box.depth = font_descender
                end
            end
        end
    end

    -- Right-to-left text needs the bidi algorithm, otherwise Latin words and
    -- digits in it come out reversed. Unless bidi="no" is given, it is
    -- switched on for every paragraph with right-to-left characters. The
    -- paragraph direction then follows the first strong character of the
    -- whole paragraph, so that all its parts use the same direction.
    if bidi ~= false then
        local buf = {}
        local seen = {}
        local function collect(contents)
            local t = type(contents)
            if t == "string" then
                buf[#buf + 1] = contents
            elseif t == "number" or t == "boolean" then
                buf[#buf + 1] = tostring(contents)
            elseif t == "table" and not seen[contents] and not node.is_node(contents) then
                seen[contents] = true
                if contents.contents ~= nil then
                    collect(contents.contents)
                end
                for j = 1, #contents do
                    collect(contents[j])
                end
            end
        end
        for i = 1, #tab do
            collect(publisher.xml_helpers.element_contents(tab[i]))
        end
        local text = table.concat(buf)
        if bidi or direction == "rtl" or publisher.nodes.has_rtl(text) then
            params.bidi = true
            if not direction then
                local ok, dir = pcall(publisher.nodes.first_strong_direction, text)
                params.direction = ok and dir or nil
            end
            params.bidi_par = publisher.nodes.bidi_paragraph(text, params.direction)
        end
    end

    for i = 1, #tab do
        local thischild = tab[i]
        local eltname = publisher.xml_helpers.elementname(thischild)
        local contents = publisher.xml_helpers.element_contents(thischild)
        if eltname == "Initial" then
            params.initial = contents
        elseif eltname == "Mark" then
            append_mark_to_par(p, contents)
        elseif eltname == "Image" then
            node.set_attribute(contents[1], publisher.att_dontadjustlineheight, 1)
            p:append(contents[1], params)
        elseif eltname == "Box" then
            publisher.attribute_helpers.setprop(contents, "inline", true)
            node.set_attribute(contents, publisher.att_lineheight, contents.height)
            p:append(contents, params)
        else
            p:append(contents, params)
        end
    end
    if publisher.options.format == "PDF/UA" then
        if not params.role then
            main.log("error", "Paragraph: role unknown", lineinfo(layoutxml))
        else
            p.parent = params.parent
            p.role = params.role
            p.rolecounter = params.rolecounter
            p.id = publisher.roles_a[params.role] .. "_" .. tostring(params.rolecounter)
            p.structpos = params.structpos
            p.actualtext = params.actualtext
            p.langtag = publisher.nodes.wordlanguage(params.languagecode)
            p.structchain = params.structchain
        end
    end
    return p
end

-- PDFOptions
-- ------------
-- Sets number of copies and such. See #57
---@param layoutxml table
---@param dataxml table
---@return any
function commands.pdfoptions(layoutxml, dataxml)
    local author = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "author", "string")
    local colorprofile = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "colorprofile", "string")
    local copyright = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "copyright", "string")
    local copyrighturl = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "copyrighturl", "string")
    local creator = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "creator", "string")
    local displaymode = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "displaymode", "string")
    local dpi = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "dpi", "number")
    local duplex = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "duplex", "string")
    local format = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "format", "string")
    local hyperlinksbordercolor =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "hyperlinksbordercolor", "string")
    local hyperlinkbordercolor = publisher.attribute_helpers.read_attribute(
        layoutxml,
        dataxml,
        "hyperlinkbordercolor",
        "string",
        hyperlinksbordercolor
    )
    local hyperlinkborderwidth =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "hyperlinkborderwidth", "width_sp")
    local interwordspace = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "interwordspace", "boolean")
    local logicaltextorder =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "logicaltextorder", "boolean")
    local keywords = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "keywords", "string")
    local nc = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "numcopies", "number")
    local pagelayout = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "pagelayout", "string")
    local picktray = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "picktraybypdfsize", "boolean")
    local printscaling = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "printscaling", "string")
    local producer = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "producer", "string")
    local showbookmarks = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "showbookmarks", "boolean")
    local showhyperlinks =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "showhyperlinks", "boolean", false)
    local subject = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "subject", "string")
    local title = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "title", "string")

    if title then
        publisher.options.documenttitle = title
    end
    if author then
        publisher.options.documentauthor = author
    end
    if creator then
        publisher.options.documentcreator = creator
    end
    if producer then
        if not publisher.pro then
            main.log("error", "Setting the producer needs a pro plan")
            publisher.has_pro_error = true
            return nil
        end

        publisher.options.documentproducer = producer
    end
    if subject then
        publisher.options.documentsubject = subject
    end
    if keywords then
        publisher.options.documentkeywords = keywords
    end
    if copyright then
        publisher.options.documentcopyright = copyright
    end
    if copyrighturl then
        publisher.options.documentcopyrighturl = copyrighturl
    end
    if dpi then
        publisher.options.dpi = dpi
    end
    if showhyperlinks then
        publisher.options.showhyperlinks = showhyperlinks
    end
    if hyperlinkbordercolor then
        publisher.options.hyperlinkbordercolor = hyperlinkbordercolor
    end
    if hyperlinkborderwidth then
        publisher.options.hyperlinkborderwidth = hyperlinkborderwidth
    end
    if nc then
        publisher.viewerpreferences.numcopies = nc
    end

    if pagelayout == "twocolumnleft" then
        publisher.options.pagelayout = "TwoColumnLeft"
    elseif pagelayout == "twocolumnright" then
        publisher.options.pagelayout = "TwoColumnRight"
    elseif pagelayout == "twopageleft" then
        publisher.options.pagelayout = "TwoPageLeft"
    elseif pagelayout == "twopageright" then
        publisher.options.pagelayout = "TwoPageRight"
    elseif pagelayout == "onecolumn" then
        publisher.options.pagelayout = "OneColumn"
    elseif pagelayout == "singlepage" then
        publisher.options.pagelayout = "SinglePage"
    end

    if displaymode == "attachments" then
        publisher.options.displaymode = "UseAttachments"
    elseif displaymode == "bookmarks" then
        publisher.options.displaymode = "UseOutlines"
    elseif displaymode == "fullscreen" then
        publisher.options.displaymode = "FullScreen"
    elseif displaymode == "thumbnails" then
        publisher.options.displaymode = "UseThumbs"
    end

    if showbookmarks then
        publisher.options.displaymode = "UseOutlines"
        main.log(
            "warn",
            "PDFOptions/showbookmarks is deprecated and will be removed in version 5. Please use displaymode instead"
        )
    end

    if printscaling then
        if printscaling == "appdefault" then
            publisher.viewerpreferences.printscaling = "AppDefault"
        elseif printscaling == "none" then
            publisher.viewerpreferences.printscaling = "None"
        else
            publisher.viewerpreferences.printscaling = ""
        end
    end

    if picktray ~= nil then
        publisher.viewerpreferences.picktray = tostring(picktray)
    end

    if duplex then
        if duplex == "simplex" then
            publisher.viewerpreferences.duplex = "Simplex"
        elseif duplex == "duplexflipshortedge" then
            publisher.viewerpreferences.duplex = "DuplexFlipShortEdge"
        elseif duplex == "duplexfliplongedge" then
            publisher.viewerpreferences.duplex = "DuplexFlipLongEdge"
        else
            publisher.viewerpreferences.duplex = ""
        end
    end

    if colorprofile then
        spotcolors.set_colorprofile(colorprofile)
    end
    if interwordspace ~= nil then
        publisher.options.interwordspace = interwordspace
    end
    if logicaltextorder ~= nil then
        publisher.options.logicaltextorder = logicaltextorder
    end

    if format then
        publisher.options.format = format
        -- PDF/X-3 is based on PDF 1.3 (no object streams). PDF/UA-1 is
        -- based on PDF 1.7 and allows them.
        if format == "PDF/X-3" or format == "PDF/X-4" then
            pdf.setobjcompresslevel(0)
        end
        if format == "PDF/X-3" or format == "PDF/X-4" or format == "PDF/UA" then
            if not title then
                publisher.options.documenttitle = "document"
            end
        end
        if format == "PDF/X-3" then
            publisher.options.format = "PDF/X-3:2002"
        end
    end
end

-- PlaceObject
-- -----------
-- Emit a rectangular object. The object can be
-- one of `Textblock`, `Table`, `Image`, `Box` or `Rule`.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.place_object(layoutxml, dataxml)
    local absolute_positioning = false
    local column = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "column", "string")
    local row = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "row", "string")
    local area = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "area", "string")
    local allocate = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "allocate", "string")
    local clipatmargin =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "clipatmargin", "boolean", false)
    local framecolor = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "framecolor", "string")
    local backgroundcolor = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "background-color", "string")
    backgroundcolor =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "backgroundcolor", "string", backgroundcolor)
    local rulewidth_sp = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "rulewidth", "length_sp", 26312) -- 0.4bp
    local maxheight = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "maxheight", "number")
    local onpage = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "page", "string")
    local keepposition =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "keepposition", "boolean", false)
    local frame = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "frame", "string")
    local background = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "background", "string")
    local groupname = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "groupname", "string")
    local valign = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "valign", "string")
    local halign = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "halign", "string")
    local hreference = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "hreference", "string")
    local vreference = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "vreference", "string")
    local rotate = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "rotate", "number")
    local origin_x = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "origin-x", "string", nil, "origin")
    local origin_y = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "origin-y", "string", nil, "origin")
    local b_b_r_radius =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "border-bottom-right-radius", "string")
    local b_t_r_radius =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "border-top-right-radius", "string")
    local b_t_l_radius =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "border-top-left-radius", "string")
    local b_b_l_radius =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "border-bottom-left-radius", "string")
    local allocate_left = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "allocate-left", "width_sp")
    local allocate_right = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "allocate-right", "width_sp")
    local allocate_top = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "allocate-top", "height_sp")
    local allocate_bottom =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "allocate-bottom", "height_sp")

    local css_rules, css_important = publisher.css:rules()
    if rotate and tonumber(rotate) % 360 ~= 0 then
        allocate = "no"
    end

    if origin_x == "left" then
        origin_x = 0
    elseif origin_x == "center" then
        origin_x = 50
    elseif origin_x == "right" then
        origin_x = 100
    end
    if origin_y == "top" then
        origin_y = 0
    elseif origin_y == "center" then
        origin_y = 50
    elseif origin_y == "bottom" then
        origin_y = 100
    end

    if publisher.current_group and area and area ~= publisher.default_areaname then
        main.log("error", "Areas can't be combined with groups")
    end
    area = area or publisher.default_area or publisher.default_areaname
    local save_current_area
    save_current_area = dataxml.vars["__currentarea"]
    dataxml.vars["__currentarea"] = area
    framecolor = framecolor or "black"

    if onpage then
        if onpage == "next" then
            onpage = publisher.current_pagenumber + 1
        elseif tonumber(onpage) then
            onpage = tonumber(onpage)
        end
    end

    publisher.page_helpers.setup_page(onpage, "commands#PlaceObject", dataxml)
    local current_grid
    if onpage then
        current_grid = assert(publisher.pages[onpage]).grid
    else
        current_grid = assert(publisher.current_grid)
    end

    if (column and not tonumber(column)) or (row and not tonumber(row)) then
        absolute_positioning = true
    end

    if column and absolute_positioning then
        if tonumber(column) then
            -- looks like column is a string
            column = current_grid:posx_sp(column)
        else
            column = tex.sp(column)
        end
    end

    if row and absolute_positioning then
        if tonumber(row) then
            row = current_grid:posy_sp(row)
        else
            row = tex.sp(row)
        end
    end

    if absolute_positioning then
        if not (row and column) then
            main.log("error", "“Column” and “Row” must be given with absolute positioning (PlaceObject).")
            return
        end
    end

    -- remember the current maximum width for later
    local current_maxwidth
    dataxml.vars["__row"] = row
    dataxml.vars["__column"] = column
    current_maxwidth = dataxml.vars["__maxwidth"]

    local mw = current_grid:number_of_columns(area)
    local mh = current_grid:number_of_rows(area)
    if not mw then
        main.log("error", "Something is wrong with the current page, expect strange results")
        return
    end

    if absolute_positioning == false then
        if tonumber(column) then
            mw = current_grid:width_sp(mw - column + 1)
        else
            mw = current_grid:width_sp(mw)
        end
        mh = current_grid:height_sp(mh)
        if not allocate then
            allocate = "yes"
        end
    else
        mw = tex.pdfpagewidth
        mh = tex.pdfpageheight
        if not allocate then
            allocate = "no"
        end
    end
    dataxml.vars["__maxwidth"] = mw
    dataxml.vars["__maxheight"] = mh

    local current_row_start = current_grid:current_row(area)
    if not current_row_start then
        return nil
    end
    -- jump to the next row if the requested column is < than the current column
    if absolute_positioning == false and column and tonumber(column) < current_grid:current_column(area) then
        publisher.page_helpers.next_row(nil, area, 1, dataxml)
    end
    -- In grid positioning mode a non-numeric column would have set
    -- absolute_positioning above, so the tonumber call cannot return nil here.
    local current_column_start = tonumber(column or current_grid:current_column(area)) --[[@as integer]]

    -- current_height is the remaining space on the current page in sps
    local maxcells = maxheight or current_grid:number_of_rows(area)
    if not tonumber(maxcells) then
        main.log("error", "Cannot calculate the number of rows in the area", "area", area)
        return
    end
    local areaheight = maxcells * current_grid.gridheight + (maxcells - 1) * current_grid.grid_dy
    local options = {}
    if publisher.current_group == nil then
        options.ht_max = areaheight
        if vreference == "bottom" then
            options.current_height = areaheight
        elseif vreference == "middle" then
            -- incorrect, but irrelevant since vreference==middle only in
            -- absolute positioning
            options.current_height = areaheight
        else
            if absolute_positioning then
                options.current_height = areaheight - row
            else
                local remaining_height = current_grid:remaining_height_sp(row, area, tonumber(column))
                options.current_height = math.min(remaining_height, areaheight)
            end
        end
    else
        options.ht_max = publisher.maxdimen
        options.current_height = publisher.maxdimen
    end

    -- no table splitting in AtPageShipout
    if (allocate == "no" or publisher.pagebreak_impossible) and publisher.current_group == nil then
        options.current_height = areaheight
    end

    local tab = publisher.dispatch.dispatch(layoutxml, dataxml, options)

    -- reset the current maxwidth
    dataxml.vars["__maxwidth"] = current_maxwidth
    local objects = {}
    local object, objecttype

    if groupname then
        if not publisher.groups[groupname] then
            main.log("error", string.format("Unknown group %q in PlaceObject", groupname))
        else
            local g = publisher.groups[groupname]
            objects[1] = { object = node.copy(g.contents), objecttype = string.format("Group (%s)", groupname) }
            if publisher.options.showgroups then
                local p = node.new(publisher.whatsit_node, publisher.pdf_literal_whatsit)
                if g.contents == nil then
                    main.log("error", "Group contents is nil", "groupname", groupname)
                else
                    p.data = grid_module.draw_grid_group(g)
                    publisher.attribute_helpers.setprop(p, "origin", "trace group")
                    objects[1].object.head = node.insert_before(objects[1].object.head, objects[1].object.head, p)
                end
            end
        end
    else
        for _, j in ipairs(tab) do
            object = publisher.xml_helpers.element_contents(j)
            objecttype = publisher.xml_helpers.elementname(j)
            if objecttype == "Image" then
                -- return value is a table, #1 is the image, #2 is the allocation grid
                objects[#objects + 1] = { object = object[1], objecttype = objecttype, allocate_matrix = object[2] }
            elseif objecttype == "Mark" then
                -- Mark as direct child of PlaceObject (without Action wrapper)
                objects[#objects + 1] = { object = mark_to_hbox(object), objecttype = "Action" }
            elseif objecttype == "Action" then
                -- Action contains Mark/AddToList whatsit nodes in a par, pack into zero-width hbox
                local head, tail
                for i = 1, #object do
                    local n = object[i].contents
                    if n then
                        if head then
                            tail.next = n
                        else
                            head = n
                        end
                        tail = node.tail(n)
                    end
                end
                local hbox = node.hpack(head, 0, "exactly")
                objects[#objects + 1] = { object = hbox, objecttype = objecttype }
            else
                if type(object) == "table" then
                    -- last page of balanced objects must not change active frame
                    -- see last lines of place_object
                    objects.balance = object.balance
                    objects.break_pagetype = object.break_pagetype
                    objects.break_pagetype_layoutxml = object.break_pagetype_layoutxml
                    objects.break_pagetype_dataxml = object.break_pagetype_dataxml
                    for i = 1, #object do
                        objects[#objects + 1] = { object = object[i], objecttype = objecttype }
                    end
                else
                    if objecttype == "Bookmark" then
                        -- ignore
                    else
                        objects[#objects + 1] = { object = object, objecttype = objecttype }
                    end
                end
            end
        end
    end
    for i = 1, #objects do
        if not onpage then
            current_grid = assert(publisher.current_grid)
        end
        local framewidth
        object = objects[i].object
        objecttype = objects[i].objecttype

        if background == "full" or css_rules["background-color"] then
            object = publisher.drawing.background(
                object,
                publisher.css.pick(css_rules, css_important, "background-color", backgroundcolor),
                "PlaceObject"
            )
        end
        if frame == "solid" then
            framewidth = rulewidth_sp
            object = publisher.drawing.frame({
                box = object,
                colorname = framecolor,
                rulewidth = rulewidth_sp,
                b_b_r_radius = tex.sp(b_b_r_radius or 0),
                b_t_r_radius = tex.sp(b_t_r_radius or 0),
                b_t_l_radius = tex.sp(b_t_l_radius or 0),
                b_b_l_radius = tex.sp(b_b_l_radius or 0),
            })
        else
            -- set to 0 so framewidth in parameter below
            framewidth = 0
        end
        if not object then
            main.log("error", "Something is wrong with <PlaceObject>, content is missing")
            return
        end
        if publisher.options.showobjects then
            publisher.drawing.boxit(object)
        end
        assert(object.width, "Can't determine object width")
        local width_in_gridcells = current_grid:width_in_gridcells_sp(object.width)
        local height_in_gridcells =
            current_grid:height_in_gridcells_sp(object.height + object.depth, { floor = (valign == "bottom") })

        if absolute_positioning then
            -- With absolute positioning both row and column are numbers in sp,
            -- guaranteed by the guard right after the sp conversion above.
            ---@cast row number
            ---@cast column number
            if hreference == "right" then
                column = column - object.width
            elseif hreference == "center" then
                column = column - object.width / 2
            end
            local top = row + current_grid.extra_margin
            if vreference == "bottom" then
                if rotate == -90 then
                    -- ok, no adjustment
                elseif rotate == 90 then
                    top = top - object.width
                else
                    top = top - object.height
                end
            elseif vreference == "middle" then
                top = top - object.height / 2
            elseif vreference == "top" then
                if rotate == -90 then
                    top = top + object.width
                end
            end
            publisher.page_helpers.output_absolute_position({
                nodelist = object,
                clipatmargin = clipatmargin,
                origin_x = origin_x,
                origin_y = origin_y,
                allocate = allocate == "yes",
                allocate_matrix = objects[i].allocate_matrix,
                allocate_left = allocate_left,
                allocate_right = allocate_right,
                allocate_top = allocate_top,
                allocate_bottom = allocate_bottom,
                grid = current_grid,
                keepposition = keepposition,
                rotate = rotate,
                x = column + current_grid.extra_margin,
                y = top,
            })
        else
            -- Look for a place for the object
            local current_row
            -- local current_row = current_grid:current_row(area)
            if not node.has_field(object, "width") then
                main.log("warn", "Can't calculate with object's width!")
            end
            -- w("PlaceObject: finished calculating width: wd=%d,ht=%d",width_in_gridcells,height_in_gridcells)
            -- w("PlaceObject: find suitable row for object, current_row = %d",row or current_grid:current_row(area) or "-1")
            if row then
                if vreference == "bottom" then
                    current_row = row - height_in_gridcells + 1
                elseif vreference == "middle" then
                    current_row = row - math.round(height_in_gridcells / 2, 0) + 1
                else
                    current_row = row
                end
            else
                current_row = nil
            end

            if hreference == "right" then
                current_column_start = current_column_start - width_in_gridcells + 1
            elseif hreference == "center" then
                current_column_start = current_column_start - math.round(width_in_gridcells / 2, 0) + 1
            end

            -- While (not found a free area) switch to next frame
            while current_row == nil do
                if not column then
                    -- no row or column given. So I'll look for the values myself:
                    if current_column_start + width_in_gridcells - 1 > current_grid:number_of_columns() then
                        current_column_start = 1
                    end
                end

                if publisher.current_group then
                    current_row = current_grid:find_suitable_row(
                        current_column_start,
                        width_in_gridcells,
                        height_in_gridcells,
                        area,
                        nil,
                        dataxml
                    )
                    if not current_row then
                        -- should not happen, the group grid grows on demand
                        main.log("error", "No suitable row found in group", "type", objecttype, lineinfo(layoutxml))
                        current_row = 1
                    end
                else
                    -- the current grid is different when in a group
                    current_row = current_grid:find_suitable_row(
                        current_column_start,
                        width_in_gridcells,
                        height_in_gridcells,
                        area,
                        nil,
                        dataxml
                    )
                    if not current_row then
                        main.log("warn", "No suitable row found", "type", objecttype, lineinfo(layoutxml))
                        publisher.page_helpers.next_area(area, nil, dataxml, "place_object no current row")
                        publisher.page_helpers.setup_page(nil, "commands#PlaceObject", dataxml)
                        current_grid = assert(publisher.current_grid)
                        current_row = current_grid:current_row(area)
                        -- keep an explicitly requested column on the new area/page
                        if not column then
                            current_column_start = 1
                        end
                    end
                end
            end
            -- if the object has no height (for example an Action node), we don't move the cursor
            if height_in_gridcells == 0 then
                allocate = "no"
            end
            main.log(
                "debug",
                "PlaceObject",
                "type",
                objecttype,
                "col",
                tostring(math.floor(current_column_start)),
                "row",
                tostring(math.floor(current_row)),
                "wd",
                width_in_gridcells,
                "ht",
                height_in_gridcells,
                "page",
                onpage or publisher.current_pagenumber
            )
            publisher.page_helpers.output_at({
                nodelist = node.copy(object),
                x = current_column_start,
                y = current_row,
                allocate = (allocate == "yes"),
                area = area,
                valign = valign,
                halign = halign,
                allocate_matrix = objects[i].allocate_matrix,
                pagenumber = onpage,
                keepposition = keepposition,
                grid = current_grid,
                rotate = rotate,
                origin_x = origin_x,
                origin_y = origin_y,
                framewidth = framewidth,
                allocate_left = allocate_left,
                allocate_right = allocate_right,
                allocate_top = allocate_top,
                allocate_bottom = allocate_bottom,
                vreference = vreference,
                clipatmargin = clipatmargin,
            })
            row = nil -- the current rows is not valid anymore because an object is already rendered
            node.flush_list(object)
        end -- no absolute positioning
        if i < #objects then
            -- don't switch when inside a group
            if publisher.current_group == nil then
                -- Table/break-pagetype is evaluated again at each split (the
                -- current page is still the page before the break), so an
                -- attribute value template can restrict the extra page to
                -- certain breaks, e.g. only the first one.
                local break_pagetype = objects.break_pagetype
                if objects.break_pagetype_layoutxml then
                    break_pagetype = publisher.attribute_helpers.read_attribute(
                        objects.break_pagetype_layoutxml,
                        objects.break_pagetype_dataxml,
                        "break-pagetype",
                        "string"
                    )
                    if break_pagetype == "" then
                        break_pagetype = nil
                    end
                end
                local prev_pagenumber = publisher.current_pagenumber
                publisher.page_helpers.next_area(area, nil, dataxml, "place_object not in group")
                if break_pagetype and publisher.current_pagenumber > prev_pagenumber then
                    -- Table/break-pagetype: between two parts of a split table
                    -- an extra page of the requested page type is shipped out.
                    -- Its contents must come from AtPageCreation of that page type.
                    -- The next page might have been initialized in advance (see
                    -- getheight in the split calculation); discard the empty page
                    -- so it can be re-created with the requested page type.
                    publisher.pages[publisher.current_pagenumber] = nil
                    publisher.nextpage = break_pagetype
                    publisher.page_helpers.setup_page(nil, "place_object break-pagetype", dataxml)
                    publisher.page_helpers.new_page("place_object break-pagetype", dataxml)
                end
                publisher.page_helpers.setup_page(nil, "commands#PlaceObject", dataxml)
            end
        else
            if objects.balance then
                -- a split table and the last object.
                current_grid:set_framenumber(area, 1)
                local first_free_row = current_grid:first_free_row(area, 1, dataxml) or 1
                current_grid:set_current_row(first_free_row, area)
            end
        end
    end
    -- Bug fix: was `if not allocate == "yes"`, which parses as
    -- `(not allocate) == "yes"` and is always false. The grid cursor was
    -- therefore never reset when allocate ~= "yes".
    if allocate ~= "yes" then
        current_grid:set_current_row(current_row_start)
    end

    if onpage then
        publisher.page_helpers.setup_page(nil, "commands#PlaceObject", dataxml)
        publisher.current_grid = publisher.pages[publisher.current_pagenumber].grid
    end
    dataxml.vars["__currentarea"] = save_current_area
end

-- ProcessNode
-- -----------
-- Call the given (in attribute `select`) names of elements in the data file.
-- The optional attribute `mode` must match, if given. Since the attribute `select` is a fixed
-- string, this function is rather stupid but nevertheless currently the main
-- function for processing data.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.process_node(layoutxml, dataxml)
    local copysequence
    copysequence = dataxml.sequence

    local dataxml_selection = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "select", "xpathraw")
    local mode = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "mode", "string") or ""
    local limit = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "limit", "number")

    -- To restore the current value of `__position`, we save it.
    -- The value of `__position` is available from xpath (function position()).
    local current_position
    current_position = dataxml.pos
    local element_name
    local layoutnode
    local pos = 1
    if not dataxml_selection then
        return nil
    end
    if limit then
        limit = math.min(#dataxml_selection, limit)
    else
        limit = #dataxml_selection
    end
    local items = dataxml_selection
    local save_size
    save_size = dataxml.size
    dataxml.size = limit
    for i = 1, limit do
        local elt = dataxml_selection[i]
        if publisher.options.namespaces == "strict" then
            element_name = "{" .. (elt[".__namespace"] or "") .. "}" .. elt[".__local_name"]
        else
            element_name = elt[".__local_name"]
        end

        dataxml.sequence = { items[i] }
        -- Fast path: direct lookup by mode + element name
        local modeselector = publisher.data_dispatcher[mode]
        layoutnode = modeselector and modeselector[element_name]

        -- Pattern matching fallback
        if not layoutnode then
            layoutnode = publisher.dispatch.find_matching_pattern(mode, elt, dataxml)
        end

        if not layoutnode and not modeselector then
            main.log(
                "error",
                string.format("No combination of mode %q element name %q is defined.", mode, element_name)
            )
            return
        end

        if layoutnode then
            main.log("debug", "Process node", "node", element_name, "mode", mode, "pos", string.format("%d", pos))
            dataxml.pos = pos
            publisher.dispatch.dispatch(layoutnode, dataxml)

            pos = pos + 1
        end
    end
    -- Now restore the value for the parent element
    dataxml.sequence = copysequence
    dataxml.pos = current_position
    dataxml.size = save_size
end

-- Position
-- -------
-- Used from Overlay to stack one thing on top of the first element of Overlay
---@param layoutxml table
---@param dataxml table
---@return any
function commands.position(layoutxml, dataxml)
    local x = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "x", "number")
    local y = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "y", "number")

    local tab = publisher.dispatch.dispatch(layoutxml, dataxml)
    if publisher.xml_helpers.elementname(tab[1]) == "Image" then
        return { x = x, y = y, contents = publisher.xml_helpers.element_contents(tab[1])[1] }
    else
        return { x = x, y = y, contents = tab[1].contents }
    end
end

-- PositioningFrame
-- ----------------
-- Define a rectangular area on the page where content gets placed.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.positioning_frame(layoutxml, dataxml)
    local column = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "column", "number")
    local row = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "row", "number")
    local width = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "width", "number")
    local height = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "height", "number")
    if row == nil or column == nil or width == nil or height == nil then
        if not row then
            main.log("error", "row not set in PositioningFrame")
        end
        if not column then
            main.log("error", "column not set in PositioningFrame")
        end
        if not width then
            main.log("error", "width not set in PositioningFrame")
        end
        if not height then
            main.log("error", "height not set in PositioningFrame", lineinfo(layoutxml))
        end
    end
    return {
        column = column,
        row = row,
        width = width,
        height = height,
    }
end

-- PositioningArea
-- ----------------
-- Contains one or more positioning frames.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.positioning_area(layoutxml, dataxml)
    -- Warning: if we call publisher.dispatch now, the xpath functions
    -- might depend on values on the _current_ page, which is not set!
    local colorname = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "framecolor", "string")
    local name = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "name", "string")
    local bgcolor = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "background-color", "string")
    local tab = {}
    tab.colorname = colorname
    tab.layoutxml = layoutxml
    tab.bgcolor = bgcolor
    tab.dataxml = dataxml
    tab.name = name
    return tab
end

-- Section
-- -------
-- Grouping element for organizing layout instructions. Has no effect on execution.
---@param layoutxml table
---@param dataxml table
---@param opts? table Forwarded to children.
---@return any
function commands.section(layoutxml, dataxml, opts)
    return publisher.dispatch.dispatch(layoutxml, dataxml, opts)
end

-- Record
-- ------
-- Matches an element name of the data file. To be called from ProcessNodes.
-- Supports both element="..." (exact name, fast lookup) and match="..." (pattern matching).
---@param layoutxml table
---@param dataxml table
---@return any
function commands.record(layoutxml, dataxml)
    local elementname, match, mode
    elementname = layoutxml[".__attributes"].element
    match = layoutxml[".__attributes"].match
    mode = layoutxml[".__attributes"].mode or ""

    if match and elementname then
        main.log("error", "Record: attributes 'element' and 'match' are mutually exclusive.")
        return
    end

    if match then
        local matchfunc, priority, fastpath_name = publisher.dispatch.compile_match_pattern(match)
        if fastpath_name then
            -- Simple element name pattern: use fast path
            main.log("debug", "Record", "match (fast path)", fastpath_name, "mode", mode)
            publisher.data_dispatcher[mode] = publisher.data_dispatcher[mode] or {}
            publisher.data_dispatcher[mode][fastpath_name] = layoutxml
        else
            main.log("debug", "Record", "match (pattern)", match, "mode", mode)
            publisher.data_dispatcher_patterns[mode] = publisher.data_dispatcher_patterns[mode] or {}
            table.insert(publisher.data_dispatcher_patterns[mode], {
                pattern = match,
                priority = priority,
                layoutxml = layoutxml,
                matchfunc = matchfunc,
            })
            -- Sort by priority descending so highest priority is checked first
            table.sort(publisher.data_dispatcher_patterns[mode], function(a, b)
                return a.priority > b.priority
            end)
        end
        return
    end

    if not elementname or elementname == "" then
        main.log("error", "Record: attribute 'element' or 'match' required.")
        return
    end

    if string.find(elementname, ":") and publisher.options.namespaces == "lax" then
        elementname = string.match(elementname, ":(.*)$")
    elseif publisher.options.namespaces == "strict" then
        local ns = dataxml.namespaces
        local prefix, suffix = string.match(elementname, "^(.*):(.*)$")
        if prefix then
            elementname = "{" .. ns[prefix] .. "}" .. suffix
        else
            elementname = "{" .. ns[""] .. "}" .. elementname
        end
    end

    main.log("debug", "Record", "element", elementname, "mode", mode)
    publisher.data_dispatcher[mode] = publisher.data_dispatcher[mode] or {}
    publisher.data_dispatcher[mode][elementname] = layoutxml
end

-- Rule
-- -----
-- Draw a horizontal or vertical rule
---@param layoutxml table
---@param dataxml table
---@return any
function commands.rule(layoutxml, dataxml)
    local direction = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "direction", "string")
    local length = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "length", "string")
    local rulewidth = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "rulewidth", "string")
    local dashed = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "dashed", "boolean")
    local color = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "color", "string")

    local css_rules, css_important = publisher.css:rules()

    local colorname = publisher.css.pick(css_rules, css_important, "background-color", color) or "black"
    -- #hexvalue -> colorname

    if tonumber(length) then
        if direction == "horizontal" then
            length = publisher.current_grid:width_sp(length)
        elseif direction == "vertical" then
            length = publisher.current_grid:height_sp(length)
        else
            main.log(
                "error",
                string.format("Attribute “direction” with “Rule”: unknown direction: %q", direction)
            )
        end
    else
        length = tex.sp(length)
    end
    length = sp_to_bp(length)

    rulewidth = publisher.css.pick(css_rules, css_important, "height", rulewidth) or "1pt"
    if tonumber(rulewidth) then
        if direction == "horizontal" then
            rulewidth = publisher.current_grid.gridwidth * rulewidth
        elseif direction == "vertical" then
            rulewidth = publisher.current_grid.gridheight * rulewidth
        end
    else
        rulewidth = tex.sp(rulewidth)
    end
    rulewidth = math.round(sp_to_bp(rulewidth), 3)
    local n = node.new("whatsit", "pdf_literal")
    n.mode = 0
    local dashpattern
    if dashed then
        -- 3 * rule width seems to be a reasonable dash pattern
        dashpattern = string.format("[%g] 0 d", 3 * rulewidth)
    else
        dashpattern = ""
    end
    local colentry = colors_module.get_colentry_from_name(colorname, "black")
    if direction == "horizontal" then
        n.data = string.format("q %g w %s %s 0 0 m %g 0 l S Q", rulewidth, dashpattern, colentry.pdfstring, length)
    elseif direction == "vertical" then
        n.data = string.format("q %g w %s %s 0 0 m 0 %g l S Q", rulewidth, dashpattern, colentry.pdfstring, -length)
    else
        --
    end
    if colentry.alpha then
        publisher.attribute_helpers.set_attribute(n, "color", colentry.index)
    end
    n = node.hpack(n)
    return n
end

-- SaveDataset
-- -----------
-- Write a Lua table representing an XML file to the disk. See `#load_dataset` for the opposite.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.save_dataset(layoutxml, dataxml)
    local towrite, tmp, tab
    -- filename is obsolete, LoadDataset has "name" too. And it is actually not a filename, just part
    -- of it.
    local filename = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "filename", "string")
    local name = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "name", "string")
    local elementname = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "elementname", "string")
    local selection = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "select", "string")
    local attributes = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "attributes", "xpathraw")
    name = name or filename

    assert(name)
    assert(elementname)

    tmp = {}
    if attributes then
        for i = 1, #attributes do
            if publisher.xml_helpers.elementname(attributes[i]) == "Attribute" then
                for k, v in pairs(publisher.xml_helpers.element_contents(attributes[i])) do
                    if k ~= ".__type" then
                        tmp[k] = v
                    end
                end
            end
        end
    end
    if selection then
        local seq, msg = dataxml:eval(selection)
        if msg then
            main.log("error", msg)
        end
        tab = seq
    else
        tab = publisher.dispatch.dispatch(layoutxml, dataxml)
    end

    for i = 1, #tab do
        local eltname = tab[i].elementname
        if eltname == "Element" then
            tmp[#tmp + 1] = publisher.xml_helpers.element_contents(tab[i])
        elseif eltname == "elementstructure" or eltname == "Makeindex" then
            for j = 1, #publisher.xml_helpers.element_contents(tab[i]) do
                tmp[#tmp + 1] = publisher.xml_helpers.element_contents(tab[i])[j]
            end
        else
            tmp[#tmp + 1] = tab[i]
        end
    end

    -- tmp has now this structure:
    --    tmp = {
    --      [1] = {
    --        [".__parent"] =
    --        [".__local_name"] = "bar"
    --        ["att1"] = "1"
    --      },
    --      [2] = {
    --        [".__parent"] =
    --        [".__local_name"] = "bar"
    --        ["att2"] = "2"
    --      },
    --      [3] = {
    --        [".__parent"] =
    --        [".__local_name"] = "bar"
    --        ["att3"] = "3"
    --      },
    --    },
    tmp[".__local_name"] = elementname
    local full_filename = tex.jobname .. "-" .. name .. ".xml"
    local file = io.open(full_filename, "wb")
    if file == nil then
        main.log("error", "SaveDataset: could not open file for writing", "filename", full_filename)
        return
    end
    towrite = publisher.xml_helpers.xml_to_string(tmp)
    file:write(towrite)
    file:close()
end

-- SavePages
-- ---------
-- Save pages for later restore
---@param layoutxml table
---@param dataxml table
---@return any
function commands.save_pages(layoutxml, dataxml)
    local pagestore_name = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "name", "string")

    if publisher.forward_pagestore[pagestore_name] == nil then
        -- backwards mode. First save_pages, then insert_pages
        local save_current_pagenumber = publisher.current_pagenumber
        main.log("info", "SavePages backwards mode", "start page", save_current_pagenumber, "name", pagestore_name)
        publisher.current_pagestore_name = pagestore_name
        publisher.pagestore[pagestore_name] = { grids = {} }
        local tab = publisher.dispatch.dispatch(layoutxml, dataxml)
        publisher.page_helpers.new_page("save_pages", dataxml)
        for i = save_current_pagenumber, publisher.current_pagenumber - 1 do
            publisher.pages[i] = nil
        end
        publisher.current_pagestore_name = nil
        publisher.current_pagenumber = save_current_pagenumber

        return tab
    else
        -- forward mode. First insert pages then save pages
        -- Run NewPage if the current page is not finished
        if publisher.page_helpers.page_initialized_p(publisher.current_pagenumber) then
            publisher.page_helpers.new_page("save_pages forward mode", dataxml)
        end
        local save_current_pagenumber = publisher.current_pagenumber
        local ps = publisher.pagestore[pagestore_name]
        local number_of_pages = ps[1]
        local location = ps[2]
        main.log("info", "SavePages forward mode", "number of pages", number_of_pages, "insert location", location)
        -- oldbookmarkspos = the number of bookmarks before the insert pages command
        local oldbookmarkspos = ps[3]
        local bookmarkscount = #publisher.bookmarks
        publisher.current_pagenumber = location
        -- We need to set the destination before the pages are created
        -- since the callback for page ordering is called after
        -- each shipout.
        publisher.nextpage = ps.pagetype
        local tab = publisher.dispatch.dispatch(layoutxml, dataxml)

        local realpagecount = publisher.current_pagenumber - location + 1
        if realpagecount ~= number_of_pages then
            main.log(
                "error",
                "SavePages: incorrect number of pages.",
                "expected",
                number_of_pages,
                "got",
                realpagecount
            )
            return tab
        end

        -- for next pages, if any:
        publisher.page_helpers.new_page("save_pages forward mode 2", dataxml)

        -- If bookmarks are used in SavePages, we need to insert them at the
        -- correct location (InsertPages)
        local newbookmarkscount = #publisher.bookmarks
        if newbookmarkscount > bookmarkscount then
            local tmpbookmarks = {}
            for i = bookmarkscount + 1, newbookmarkscount do
                local item = table.remove(publisher.bookmarks, i)
                table.insert(tmpbookmarks, item)
            end
            for i = 1, #tmpbookmarks do
                local pos = oldbookmarkspos + i
                table.insert(publisher.bookmarks, pos, tmpbookmarks[i])
            end
        end

        publisher.current_pagenumber = save_current_pagenumber
        return tab
    end
end

-- SetGrid
-- -------
-- Set the grid to the given values.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.set_grid(layoutxml, dataxml)
    local wd = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "width", "string")
    local ht = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "height", "string")
    local nx = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "nx", "string")
    local ny = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "ny", "string")
    local dx = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "dx", "length_sp")
    local dy = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "dy", "length_sp")
    if not (wd or ht or nx or ny) then
        main.log("error", "SetGrid: you must set nx and ny or width and height", lineinfo(layoutxml))
        return
    end
    publisher.options.gridset = true
    publisher.options.gridcells_dx = dx
    publisher.options.gridcells_dy = dy

    local _nx = tonumber(nx)
    local _ny = tonumber(ny)
    if _nx then
        publisher.options.gridcells_x = _nx
        publisher.options.gridwidth = 0
    else
        if tonumber(wd) then
            main.log("error", "SetGrid: width must be a length (with unit). Setting it to 1cm.")
            wd = "1cm"
        end
        if wd == nil then
            main.log("error", "Grid width not set", lineinfo(layoutxml))
        else
            publisher.options.gridwidth = tex.sp(wd) or 0
            publisher.options.gridcells_x = 0
        end
    end
    if _ny then
        publisher.options.gridcells_y = _ny
        publisher.options.gridheight = 0
    else
        if tonumber(ht) then
            main.log("error", "SetGrid: height must be a length (with unit). Setting it to 1cm.")
            ht = "1cm"
        end
        publisher.options.gridheight = tex.sp(ht) or 0
        publisher.options.gridcells_y = 0
    end
end

-- Sequence
-- --------
-- Get parts of the data. Can be stored in a variable. Obsolete, can be removed (2.9.3).
---@param layoutxml table
---@param dataxml table
---@return any
function commands.sequence(layoutxml, dataxml)
    local selection = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "select", "xpathraw")
    return selection
end

-- SetVariable
-- -----------
-- Assign a value to a variable.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.setvariable(layoutxml, dataxml)
    local trace_p = publisher.options.showassignments
        or publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "trace", "boolean")
    local selection = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "select", "rawstring")
    local varname = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "variable", "string")
    local typ = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "type", "string", "sd")
    local execute = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "execute", "string", "now")
    -- FIXME: if the variable contains nodes, the must be freed.

    if not varname then
        main.log("error", "Variable name in “SetVariable” not recognized")
        return
    end
    local contents

    if execute == "later" then
        local save = {}
        if selection then
            save = selection
        else
            save[#save + 1] = "expand"
            for i = 1, #layoutxml do
                save[#save + 1] = layoutxml[i]
            end
        end
        dataxml.vars[varname] = save
        return
    else
        if selection then
            local seq, msg = dataxml:eval(selection)
            if msg then
                main.log("error", msg, lineinfo(layoutxml))
            end
            dataxml.vars[varname] = seq
            contents = seq
        else
            local tab = publisher.dispatch.dispatch(layoutxml, dataxml)
            contents = tab
        end
    end

    if type(contents) == "table" then
        local ret
        local has_element = false
        for i = 1, #contents do
            local thiscontents = contents[i]
            if type(thiscontents) == "table" and thiscontents.elementname then
                local eltname = publisher.xml_helpers.elementname(thiscontents)
                local element_contents = publisher.xml_helpers.element_contents(thiscontents)
                if eltname == "Sequence" or eltname == "Value" or eltname == "SortSequence" then
                    if type(element_contents) == "table" then
                        ret = ret or {}
                        if getmetatable(ret) == nil then
                            setmetatable(ret, { __concat = table.__concat })
                        end
                        ret = ret .. element_contents
                    elseif type(element_contents) == "string" then
                        local rettype = type(ret)
                        if rettype == "table" then
                            ret[#ret + 1] = element_contents
                        elseif rettype == "string" then
                            ret = ret .. element_contents
                        end
                    elseif type(element_contents) == "number" then
                        ret = ret or ""
                        ret = ret .. tostring(element_contents)
                    elseif type(element_contents) == "nil" then
                        -- ignore
                    else
                        main.log("error", string.format("Unknown type: %q", type(element_contents)))
                        ret = nil
                    end
                elseif eltname == "elementstructure" then
                    for j = 1, #element_contents do
                        ret = ret or {}
                        local itm = element_contents[j]
                        -- A document node (the implicit wrapper of a constructed
                        -- variable) is dissolved: splice its children, document
                        -- nodes never nest (XSLT 2.0 §5.7.1).
                        if type(itm) == "table" and itm[".__type"] == "document" then
                            for k = 1, #itm do
                                ret[#ret + 1] = itm[k]
                                if type(itm[k]) == "table" and itm[k][".__type"] == "element" then
                                    has_element = true
                                end
                            end
                        else
                            ret[#ret + 1] = itm
                            if type(itm) == "table" and itm[".__type"] == "element" then
                                has_element = true
                            end
                        end
                    end
                elseif eltname == "Element" then
                    has_element = true
                    ret = ret or {}
                    ret[#ret + 1] = element_contents
                end
            end
        end
        if ret then
            if has_element then
                ret[".__type"] = "document"
                contents = { ret }
            else
                contents = ret
            end
        end
    end

    if trace_p then
        main.log("info", "SetVariable", "varname", varname or "(no variable name)", "value", tostring(contents))
        if type(contents) == "table" then
            printtable("SetVariable", contents)
        end
    end
    if varname == "_mode" then
        publisher.modes = {}
        contents = publisher.xpath.string_value(contents)
        local _modes = string.explode(tostring(contents), ",")
        for _, m in ipairs(_modes) do
            publisher.modes[m] = true
        end
    end
    publisher.utilities.flush_variable(varname)
    if string.sub(typ, 1, 2) == "mp" then
        publisher.metapostvariables[varname] = { typ = string.sub(typ, 4), contents }
    else
        dataxml.vars[varname] = contents
    end
end

-- SortSequence
-- ------------
-- Sort a sequence.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.sort_sequence(layoutxml, dataxml)
    local selection = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "select", "string")
    local removeduplicates =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "removeduplicates", "string")
    local criterion = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "criterion", "string")
    local numerical = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "numerical", "boolean")
    local criterium = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "criterium", "string")
    local order = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "order", "string", "ascending")

    -- spelling error in schema
    local sortkey = criterion or criterium
    local sequence
    local msg
    sequence, msg = dataxml:eval(selection)
    if msg then
        main.log("error", msg)
    end
    local tmp = {}
    if #sequence == 0 then
        tmp[1] = sequence
    else
        for i = 1, #sequence do
            tmp[i] = sequence[i]
        end
    end
    local compare
    if order == "ascending" then
        compare = function(a, b)
            return a < b
        end
    else
        compare = function(a, b)
            return a > b
        end
    end

    if numerical then
        table.sort(tmp, function(a, b)
            return compare(tonumber(a[".__attributes"][sortkey]), tonumber(b[".__attributes"][sortkey]))
        end)
    else
        table.sort(tmp, function(a, b)
            return compare(a[".__attributes"][sortkey], b[".__attributes"][sortkey])
        end)
    end

    if removeduplicates then
        local deleteme = {}
        local last_entry = { [".__attributes"] = {} }
        for i, v in ipairs(tmp) do
            if v[".__attributes"][removeduplicates] == last_entry[".__attributes"][removeduplicates] then
                deleteme[#deleteme + 1] = i
            end
            last_entry = v
        end

        for i = #deleteme, 1, -1 do
            -- backwards, otherwise the indexes would be mangled
            table.remove(tmp, deleteme[i])
        end
    end
    return tmp
end

-- Span
-- ---------
-- Surround text by some style like underline or (background-)color
---@param layoutxml table
---@param dataxml table
---@return any
function commands.span(layoutxml, dataxml)
    local backgroundcolor = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "background-color", "string")
    local bg_padding_top =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "background-padding-top", "length_sp")
    local bg_padding_bottom =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "background-padding-bottom", "length_sp")
    local fontfamilyname = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "fontfamily", "string")
    local language_name = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "language", "string")
    local letterspacing =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "letter-spacing", "booleanorlength")
    local css_rules, css_important = publisher.css:rules()
    local role = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "role", "string")

    local letterspacing_em
    if letterspacing == nil or css_important["letter-spacing"] then
        if css_rules["letter-spacing"] then
            letterspacing = tex.sp(css_rules["letter-spacing"])
        end
    elseif letterspacing == true then
        -- letter-spacing="yes": 0.1 em, converted to an absolute length in
        -- mknodes() where the font size is known.
        letterspacing = nil
        letterspacing_em = 100
    end

    backgroundcolor = publisher.css.pick(css_rules, css_important, "background-color", backgroundcolor)
    if bg_padding_top == nil or css_important["background-padding-top"] then
        if css_rules["background-padding-top"] then
            bg_padding_top = tex.sp(css_rules["background-padding-top"])
        end
    end
    if bg_padding_bottom == nil or css_important["background-padding-bottom"] then
        if css_rules["background-padding-bottom"] then
            bg_padding_bottom = tex.sp(css_rules["background-padding-bottom"])
        end
    end
    local colornumber = nil
    if backgroundcolor then
        colornumber = colors_module.colors[backgroundcolor].index
    end
    local languagecode
    if language_name then
        languagecode = publisher.language.get_languagecode(language_name)
    end

    local params = {
        fontfamily = publisher.fonts.lookup_fontfamily_name_number[fontfamilyname],
        backgroundcolor = colornumber,
        bg_padding_top = bg_padding_top,
        bg_padding_bottom = bg_padding_bottom,
        letterspacing = letterspacing,
        letterspacing_em = letterspacing_em,
        languagecode = languagecode,
    }
    local save_element_languagecode = publisher.current_element_languagecode
    if publisher.options.format == "PDF/UA" then
        -- Text in another language than the surrounding element (usually
        -- the paragraph) needs its own element for the /Lang entry. Without
        -- a role or another language the text belongs to the surrounding
        -- element.
        local enclosing = publisher.current_element_languagecode
            or publisher.current_languagecode
            or publisher.defaultlanguage
        if not role and publisher.nodes.wordlanguage(languagecode, enclosing) then
            role = "Span"
        end
        if role then
            publisher.rolecounter = publisher.rolecounter + 1
            params.role = publisher.structure_tree.get_rolenum(role)
            params.rolecounter = publisher.rolecounter
            params.parent = 0
            publisher.current_element_languagecode = languagecode or enclosing
        end
    end

    local p = publisher.par:new(nil, "span2")
    local tab = publisher.dispatch.dispatch(layoutxml, dataxml)
    publisher.current_element_languagecode = save_element_languagecode
    for _, j in ipairs(tab) do
        local c = publisher.xml_helpers.element_contents(j)
        p:append(c, params)
    end

    return p
end

---@param layoutxml table
---@param dataxml table
---@return any
function commands.structureelement(layoutxml, dataxml)
    local analyzeStructureElement
    analyzeStructureElement = function(lx, parenttable)
        local role = publisher.attribute_helpers.read_attribute(lx, dataxml, "role", "string")
        local id = publisher.attribute_helpers.read_attribute(lx, dataxml, "id", "string")
        local parent = publisher.attribute_helpers.read_attribute(lx, dataxml, "parent", "string")
        if parent then
            parenttable = publisher.structElements[parent]
        end
        local entry = {
            role = role,
            parent = parenttable,
            obj = pdf.reserveobj(),
        }
        if not parenttable then
            publisher.structElements[".root"] = entry
        else
            parenttable[#parenttable + 1] = entry
        end
        id = id or string.sub(tostring(entry), 8)
        publisher.structElements[id] = entry
        for i = 1, #lx do
            local l = lx[i]
            if type(l) == "table" then
                analyzeStructureElement(l, entry)
            end
        end

        return entry
    end

    analyzeStructureElement(layoutxml, nil)
end

-- Stylesheet
-- ----------
-- Load a CSS file or read the command's value.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.stylesheet(layoutxml, dataxml)
    local filename = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "filename", "string")
    if filename then
        publisher.css:parse(filename)
    else
        -- Concatenate all text nodes in layoutxml (handles XML comments splitting text)
        local css_content = ""
        for i = 1, #layoutxml do
            if type(layoutxml[i]) == "string" then
                css_content = css_content .. layoutxml[i]
            end
        end
        publisher.css:parsetxt(css_content)
    end
end

-- Sub
-- ---
-- Subscript. The contents of this element should be written in subscript (smaller, lower)
---@param layoutxml table
---@param dataxml table
---@return any
function commands.sub(layoutxml, dataxml)
    local p = publisher.par:new(nil, "sub")
    local tab = publisher.dispatch.dispatch(layoutxml, dataxml)
    for _, j in ipairs(tab) do
        local c = publisher.xml_helpers.element_contents(j)
        p:append(c, { verticalalign = "sub", fontsize = "small" })
    end
    return p
end

-- Sup
-- ---
-- Superscript. The contents of this element should be written in superscript (smaller, higher)
---@param layoutxml table
---@param dataxml table
---@return any
function commands.sup(layoutxml, dataxml)
    local p = publisher.par:new(nil, "sup")
    local tab = publisher.dispatch.dispatch(layoutxml, dataxml)
    for _, j in ipairs(tab) do
        local c = publisher.xml_helpers.element_contents(j)
        p:append(c, { verticalalign = "super", fontsize = "small" })
    end
    return p
end

-- Switch
-- ------
-- A case / switch instruction. Can be used on any level.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.switch(layoutxml, dataxml)
    local case_matched = false
    local otherwise, ret, elementname
    for _, case_or_otherwise_element in ipairs(layoutxml) do
        elementname = case_or_otherwise_element[".__local_name"]
        if type(case_or_otherwise_element) == "table" and elementname == "Case" and case_matched ~= true then
            local test =
                publisher.attribute_helpers.read_attribute(case_or_otherwise_element, dataxml, "test", "string")
            local seq, msg = dataxml:eval(test)
            if msg then
                main.log("error", msg)
                return nil
            end
            case_matched = publisher.xpath.boolean_value(seq)
            if case_matched then
                ret = publisher.dispatch.dispatch(case_or_otherwise_element, dataxml)
            end
        elseif type(case_or_otherwise_element) == "table" and elementname == "Otherwise" then
            otherwise = case_or_otherwise_element
        end -- case/otherwise
    end
    if otherwise and case_matched == false then
        ret = publisher.dispatch.dispatch(otherwise, dataxml)
    end
    if not ret then
        return {}
    end
    return ret
end

-- Table
-- -----
-- Typesets tabular material. Mostly like an HTML table.
---@param layoutxml table
---@param dataxml table
---@param options? table Per-call overrides (used when called from `<Textblock>`).
---@return any
function commands.table(layoutxml, dataxml, options)
    local autostretch = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "stretch", "string")
    local balance = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "balance", "boolean", false)
    local collapse = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "border-collapse", "string")
    local columndistance = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "columndistance", "length")
    -- The XPath in @eval is evaluated for its side-effects only; the result
    -- is intentionally discarded.
    local _eval = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "eval", "xpath")
    local fontname = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "fontface", "string")
    local fontfamilyname =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "fontfamily", "string", fontname)
    local padding = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "padding", "length")
    local rowdistance = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "leading", "length")
    local textformat = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "textformat", "string")
    local width = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "width", "length")
    local vexcess = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "vexcess", "string", "stretch")
    local parent = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "parent", "string")
    local role = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "role", "string")

    if fontname then
        main.log("warn", "Table/fontface is deprecated and will be removed in version 5. Please use fontfamily instead")
    end

    -- CSS: the rows and cells inherit the values in `css` (see css.lua)
    local css = publisher.css:style({
        fontfamily = fontfamilyname ~= nil or fontname ~= nil,
        textformat = textformat ~= nil,
    })
    local css_rules, css_important = publisher.css:rules()
    collapse = publisher.css.pick(css_rules, css_important, "border-collapse", collapse) or "separate"
    textformat = textformat or "__leftaligned"

    -- the padding of the cells: the attribute, then the sides from CSS
    -- (the rules deliver padding only as padding-top etc.), which the
    -- attribute covers unless they are !important
    local paddings = {}
    if padding then
        paddings.top, paddings.right, paddings.bottom, paddings.left = publisher.cssstyle.box_sides(padding)
    end
    for _, side in ipairs({ "top", "right", "bottom", "left" }) do
        local property = "padding-" .. side
        if css_rules[property] and (padding == nil or css_important[property]) then
            paddings[side] = css_rules[property]
        end
    end

    -- FIXME: leading -> row distance or so
    columndistance = tex.sp(columndistance or "0pt") or 0
    rowdistance = tex.sp(rowdistance or "0pt") or 0
    publisher.page_helpers.setup_page(nil, "commands#table", dataxml)

    if width == nil then
        local tmp = dataxml.vars["__maxwidth"]
        if tmp then
            width = tmp
        else
            main.log(
                "error",
                "Can't determine the current width. Tables in groups and data cells must contain explicit widths."
            )
            width = 50 * 2 ^ 16
        end
    else
        if tonumber(width) ~= nil then
            width = publisher.current_grid:width_sp(width)
        else
            width = tex.sp(width)
        end
    end
    if not width then
        main.log("error", "Can't get the width of the table!")
        local rule =
            publisher.nodes.add_rule(nil, "head", { height = 100 * 2 ^ 16, width = 100 * 2 ^ 16 }, "width error")
        local v = node.vpack(rule)
        return v
    end

    if not fontfamilyname then
        fontfamilyname = "text"
    end
    local fontfamily = publisher.fonts.lookup_fontfamily_name_number[fontfamilyname]

    if fontfamily == nil then
        main.log("error", string.format("Fontfamily %q not found.", fontfamilyname or "???"))
        fontfamily = 1
    end
    fontfamily = publisher.cssstyle.inherit_fontfamily(css, fontfamily)
    publisher.current_fontfamily = fontfamily
    local tab = {}
    local tab_tmp = publisher.dispatch.dispatch(layoutxml, dataxml)

    for i = 1, #tab_tmp do
        local eltname = publisher.xml_helpers.elementname(tab_tmp[i])
        if
            eltname == "Tr"
            or eltname == "Columns"
            or eltname == "Tablehead"
            or eltname == "Tablefoot"
            or eltname == "Tablerule"
            or eltname == "TableNewPage"
        then
            tab[#tab + 1] = tab_tmp[i]
        elseif eltname == "Value" then
            -- ignore
        else
            if eltname and eltname ~= "elementstructure" then
                main.log("debug", "Ignore command in table", "cmd", eltname)
            end
        end
    end
    local t = require("publisher.tabular")
    local tabular = t:new()

    tabular.tab = tab
    tabular.getheight = publisher.page_helpers.getheight
    tabular.options = options or { ht_max = 99999 * 2 ^ 16 } -- FIXME! Test - this is for tabular in tabular
    tabular.layoutxml = layoutxml
    tabular.dataxml = dataxml
    tabular.width = width
    tabular.fontfamily = fontfamily
    local fontsize = publisher.cssstyle.fontsize_of(fontfamily)
    local function padding_sp(side)
        local value = paddings[side]
        if not value then
            return 0
        end
        local sp = publisher.cssstyle.length_sp(value, fontsize)
        if not sp then
            main.log("error", "Table: invalid padding", "value", value)
            return 0
        end
        return sp
    end
    tabular.padding_left = padding_sp("left")
    tabular.padding_top = padding_sp("top")
    tabular.padding_right = padding_sp("right")
    tabular.padding_bottom = padding_sp("bottom")
    tabular.colsep = columndistance
    tabular.rowsep = rowdistance
    tabular.autostretch = autostretch
    tabular.vexcess = vexcess
    tabular.bordercollapse = collapse == "collapse"
    local eval_on_split_raw = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "eval-on-split", "string")
    if eval_on_split_raw then
        tabular.eval_on_split_layoutxml = layoutxml
        tabular.eval_on_split_dataxml = dataxml
    end
    local break_pagetype = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "break-pagetype", "string")
    if break_pagetype == "" then
        -- an empty value (e.g. from an attribute value template) means: no extra page
        break_pagetype = nil
    end

    if columndistance > 0 then
        tabular.bordercollapse_horizontal = false
    end
    if rowdistance > 0 then
        tabular.bordercollapse_vertical = false
    end
    if balance then
        local current_area
        current_area = dataxml.vars["__currentarea"]
        tabular.split = publisher.current_grid:number_of_frames(current_area)
    else
        tabular.split = 1
    end
    tabular.textformat = textformat

    dataxml.vars["_last_tr_data"] = ""

    local n = tabular:make_table(dataxml)
    if publisher.options.format == "PDF/UA" and role then
        if not parent then
            parent = "doc"
        end
        publisher.attribute_helpers.setprop(n[1], "role", publisher.structure_tree.get_rolenum(role))
        publisher.attribute_helpers.setprop(n[1], "parentid", parent)
        publisher.attribute_helpers.setprop(n[1], "rolecounter", publisher.rolecounter)
        local tblid = role .. "_" .. publisher.rolecounter
        publisher.attribute_helpers.setprop(n[1], "id", tblid)
        node.set_attribute(n[1], publisher.att_role, publisher.structure_tree.get_rolenum(role))
        publisher.rolecounter = publisher.rolecounter + 1
    end
    if not node.is_node(n) then
        n.balance = balance
        n.break_pagetype = break_pagetype
        local attributes = layoutxml[".__attributes"]
        if attributes and attributes["break-pagetype"] and string.find(attributes["break-pagetype"], "{", 1, true) then
            -- attribute value template: re-evaluated at each split in place_object
            n.break_pagetype_layoutxml = layoutxml
            n.break_pagetype_dataxml = dataxml
        end
    end
    -- Helpful for debugging purpose:
    -- for i=1,#n do
    --     publisher.setprop(n[i],"origin","table")
    -- end
    return n
end

---@class TableheadFootContents: DispatchEntry[] Dispatch result of Tablehead/Tablefoot plus attributes.
---@field page? string Pages the head/foot appears on ("all", "first", "last", "odd", "even").

-- Tablefoot
-- ---------
-- The foot gets repeated on every page.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.tablefoot(layoutxml, dataxml)
    local tab = publisher.dispatch.dispatch(layoutxml, dataxml)
    ---@cast tab TableheadFootContents
    local page = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "page", "string", "all")
    tab.page = page
    tabular_module.set_origin(tab, layoutxml, dataxml)
    return tab
end

-- Tablehead
-- ---------
-- The foot gets repeated on every page.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.tablehead(layoutxml, dataxml)
    local tab = publisher.dispatch.dispatch(layoutxml, dataxml)
    ---@cast tab TableheadFootContents
    local page = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "page", "string", "all")
    tab.page = page
    tabular_module.set_origin(tab, layoutxml, dataxml)
    return tab
end

-- TableNewPage
-- ---------
-- Page break inside a table
---@param _layoutxml table
---@param _dataxml table
---@return any
function commands.talbenewpage(_layoutxml, _dataxml)
    return {}
end

-- Tablerule
-- ---------
-- A horizontal rule that is placed between two rows.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.tablerule(layoutxml, dataxml)
    local css_rules, css_important = publisher.css:rules()

    local tab = {}
    local tmp = css_rules["height"]
    if tmp then
        tab.rulewidth = tex.sp(tmp)
    end

    local attribute = {
        ["rulewidth"] = "length",
        ["color"] = "string",
        ["start"] = "number",
        ["break-below"] = "boolean",
    }

    local tmpattr
    for attname, atttyp in pairs(attribute) do
        tmpattr = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, attname, atttyp)
        if tmpattr ~= nil then
            tab[attname] = tmpattr
        end
    end
    if tab["break-below"] == nil then
        tab["break-below"] = true
    end
    if css_important["height"] then
        tab.rulewidth = tex.sp(css_rules["height"])
    end

    local rulewidth = tab.rulewidth or tex.sp("0.25pt")
    local color = publisher.css.pick(css_rules, css_important, "background-color", tab.color)
    local start = tonumber(publisher.css.pick(css_rules, css_important, "rule-start", tab.start))

    return { rulewidth = rulewidth, color = color, start = start, breakbelow = tab["break-below"] }
end

-- Tr
-- ----
-- A table row. Consists of several Td's
---@param layoutxml table
---@param dataxml table
---@return any
function commands.tr(layoutxml, dataxml)
    local tab = {}
    local align = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "align", "string", nil, "align")
    -- CSS: the cells inherit the values in `css` (see css.lua)
    local css = publisher.css:style({ ["text-align"] = align ~= nil })
    local save_fontfamily = publisher.current_fontfamily
    publisher.current_fontfamily = publisher.cssstyle.inherit_fontfamily(css, save_fontfamily)
    local tab_tmp = publisher.dispatch.dispatch(layoutxml, dataxml)
    publisher.current_fontfamily = save_fontfamily

    local parent = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "parent", "string")
    local role = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "role", "string")

    local css_rules, css_important = publisher.css:rules()
    local function apply_css(k, v)
        if k == "vertical-align" then
            tab.valign = v
        elseif k == "background-color" then
            tab.backgroundcolor = v
        else
            tab[k] = v
        end
    end
    for k, v in pairs(css_rules) do
        apply_css(k, v)
    end

    local eltname
    -- filter things like <Message ...> that don't give sensible output
    for i = 1, #tab_tmp do
        eltname = publisher.xml_helpers.elementname(tab_tmp[i])
        if eltname == "Value" or eltname == "elementstructure" or eltname == "Message" then
            -- ignore
        else
            tab[#tab + 1] = tab_tmp[i]
        end
    end
    tab.role = role
    tab.parent = parent

    local attribute = {
        ["data"] = "xpath",
        ["valign"] = "string",
        ["background-color"] = "string",
        ["backgroundcolor"] = "string",
        ["minheight"] = "length",
        ["top-distance"] = "string",
        ["break-below"] = "string",
    }

    local tmpattr
    for attname, atttyp in pairs(attribute) do
        tmpattr = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, attname, atttyp)
        if tmpattr then
            if attname == "background-color" then
                attname = "backgroundcolor"
            end
            tab[attname] = tmpattr
        end
    end
    -- An empty background color means "not set" (see commands.td).
    if tab.backgroundcolor == "" then
        tab.backgroundcolor = nil
    end

    tabular_module.set_origin(tab, layoutxml, dataxml)
    tab.align = align
    -- !important declarations take precedence over the attributes
    for k in pairs(css_important) do
        apply_css(k, css_rules[k])
    end
    local sethead = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "sethead", "string")
    if sethead == "yes" then
        tab.sethead = 1
    elseif sethead == "clear" then
        tab.sethead = 2
    else
        tab.sethead = 0
    end

    if tab["top-distance"] then
        if tonumber(tab["top-distance"]) then
            tab["top-distance"] = publisher.current_grid.gridheight * tab["top-distance"]
        else
            tab["top-distance"] = tex.sp(tab["top-distance"])
        end
    end

    return tab
end

-- Transformation
-- --------------
-- Apply a transformation on an object for PlaceObject. Transformations can be nested.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.transformation(layoutxml, dataxml)
    local tab = publisher.dispatch.dispatch(layoutxml, dataxml)
    local matrix = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "matrix", "string")
    local origin_x =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "origin-x", "string", "50", "origin")
    local origin_y =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "origin-y", "string", "50", "origin")
    local flip = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "flip", "string", "none")

    local mirrorx, mirrory = false, false
    if flip == "none" then
        -- good, nothing to do
    elseif flip == "horizontal" then
        mirrorx = true
    elseif flip == "vertical" then
        mirrory = true
    elseif flip == "both" then
        mirrorx = true
        mirrory = true
    end

    if mirrorx or mirrory then
        local m = { 1, 0, 0, 1, 0, 0 }
        if mirrorx then
            m[1] = -1
        end
        if mirrory then
            m[4] = -1
        end
        origin_y = -50
        matrix = table.concat(m, " ")
    end
    if origin_x == "left" then
        origin_x = 0
    elseif origin_x == "center" then
        origin_x = 50
    elseif origin_x == "right" then
        origin_x = 100
    end
    if origin_y == "top" then
        origin_y = 0
    elseif origin_y == "center" then
        origin_y = 50
    elseif origin_y == "bottom" then
        origin_y = 100
    end
    for i = 1, #tab do
        local contents = publisher.xml_helpers.element_contents(tab[i])
        if node.is_node(contents) then
            if matrix then
                tab[i].contents = publisher.drawing.matrix(contents, matrix, origin_x, origin_y)
            end
        else
            for j = 1, #contents do
                if node.is_node(contents[j]) then
                    contents[j] = publisher.drawing.matrix(contents[j], matrix, origin_x, origin_y)
                end
            end
        end
    end
    return tab
end

---@class TdContents: DispatchEntry[] Dispatch result of Td plus the cell attributes read from XML/CSS.
---@field valign? string
---@field align? string
---@field backgroundcolor? string
---@field role? string
---@field parent? string
---@field graphic? string
---@field graphics? string Deprecated spelling of `graphic`.
---@field colspan? string
---@field rowspan? number
---@field rotate? number
---@field padding? string Raw padding attribute value (a length).
---@field padding_left? integer Padding in sp.
---@field padding_right? integer Padding in sp.
---@field padding_top? integer Padding in sp.
---@field padding_bottom? integer Padding in sp.

-- Td
-- -----
-- A table cell. Can have anything in it that is a horizontal box.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.td(layoutxml, dataxml)
    local align = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "align", "string", nil, "align")
    -- CSS: the cell contents inherit the values in `css` (see css.lua)
    local css = publisher.css:style({ ["text-align"] = align ~= nil })
    local save_fontfamily = publisher.current_fontfamily
    publisher.current_fontfamily = publisher.cssstyle.inherit_fontfamily(css, save_fontfamily)
    local tab = publisher.dispatch.dispatch(layoutxml, dataxml)
    publisher.current_fontfamily = save_fontfamily
    ---@cast tab TdContents
    local parent = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "parent", "string")
    local role = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "role", "string")

    local css_rules, css_important = publisher.css:rules()
    local function apply_css(k, v)
        if k == "vertical-align" then
            tab.valign = v
        elseif k == "background-color" then
            tab.backgroundcolor = v
        elseif k == "border-left-width" then
            tab["border-left"] = v
        elseif k == "border-right-width" then
            tab["border-right"] = v
        elseif k == "border-top-width" then
            tab["border-top"] = v
        elseif k == "border-bottom-width" then
            tab["border-bottom"] = v
        elseif k == "background-text" then
            local x = string.match(v, '"(.*)"')
            tab["background-text"] = x
        elseif k == "background-size" then
            tab["background-size"] = v
        elseif k == "transform" or k == "rotate" then
            tab.rotate = publisher.cssstyle.rotation(k, v)
        else
            tab[k] = v
        end
    end
    for k, v in pairs(css_rules) do
        apply_css(k, v)
    end

    local attribute = {
        ["colspan"] = "string",
        ["rowspan"] = "number",
        ["padding"] = "length",
        ["padding-top"] = "length",
        ["padding-right"] = "length",
        ["padding-bottom"] = "length",
        ["padding-left"] = "length",
        ["background-color"] = "string",
        ["backgroundcolor"] = "string",
        ["background-text"] = "string",
        ["background-textcolor"] = "string",
        ["background-transform"] = "string",
        ["background-size"] = "string",
        ["background-font-family"] = "string",
        ["graphics"] = "string",
        ["graphic"] = "string",
        ["valign"] = "string",
        ["border-left"] = "length",
        ["border-right"] = "length",
        ["border-top"] = "length",
        ["border-bottom"] = "length",
        ["border-left-color"] = "string",
        ["border-right-color"] = "string",
        ["border-top-color"] = "string",
        ["border-bottom-color"] = "string",
        ["rotate"] = "number",
    }

    -- An empty value (e.g. from border-top="{@width}" with a missing
    -- attribute) means "not set", so the CSS value or the default applies
    -- (for the background color: the row or column color).
    local tmpattr
    local attributes_set = {}
    for attname, atttyp in pairs(attribute) do
        tmpattr = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, attname, atttyp)
        if tmpattr and tmpattr ~= "" then
            attributes_set[attname] = true
            if attname == "background-color" then
                attname = "backgroundcolor"
            end
            tab[attname] = tmpattr
        end
    end
    publisher.cssstyle.padding_attribute_precedence(tab, attributes_set)

    tab.role = role
    tab.parent = parent
    -- backwards compatibility. Used to be graphics, but should be without "s" (#457)
    if tab.graphics then
        main.log("warn", "deprecation note: attribute graphics on Td should be graphic (without s)")
        tab.graphic = tab.graphics
    end

    -- !important declarations take precedence over the attributes
    for k in pairs(css_important) do
        apply_css(k, css_rules[k])
    end
    -- own or inherited text-align, unless the attribute takes precedence
    tab.align = css["text-align"] or align
    publisher.cssstyle.td_border_styles(tab, attributes_set, css_important, css.color)

    if tab["background-transform"] then
        local angle = string.match(tab["background-transform"], "rotate%((.-)deg%)")
        tab["background-angle"] = tonumber(angle)
    end

    if tab.padding then
        local top, right, bottom, left = publisher.cssstyle.box_sides(tab.padding)
        tab.padding_top = tex.sp(top)
        tab.padding_right = tex.sp(right)
        tab.padding_bottom = tex.sp(bottom)
        tab.padding_left = tex.sp(left)
    end
    if tab["padding-top"] then
        tab.padding_top = tex.sp(tab["padding-top"])
    end
    if tab["padding-bottom"] then
        tab.padding_bottom = tex.sp(tab["padding-bottom"])
    end
    if tab["padding-left"] then
        tab.padding_left = tex.sp(tab["padding-left"])
    end
    if tab["padding-right"] then
        tab.padding_right = tex.sp(tab["padding-right"])
    end
    return tab
end

-- Trace
-- -----
-- Set various tracing options
---@param layoutxml table
---@param dataxml table
---@return any
function commands.trace(layoutxml, dataxml)
    local assignments = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "assignments", "boolean")
    local debug = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "debug", "boolean")
    local grid = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "grid", "boolean")
    local groups = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "groups", "boolean")
    local gridallocation = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "gridallocation", "boolean")
    local gridlocation = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "gridlocation", "string")
    local hyphenation = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "hyphenation", "boolean")
    local kerning = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "kerning", "boolean")
    local objects = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "objects", "boolean")
    local verbose = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "verbose", "boolean")
    local textformat = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "textformat", "boolean")
    local dumpstructtree = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "dump-structtree", "boolean")
    local dumpformfields = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "dump-formfields", "boolean")

    if assignments ~= nil then
        publisher.options.showassignments = assignments
    end
    if debug ~= nil then
        publisher.options.showdebug = debug
    end
    if groups ~= nil then
        publisher.options.showgroups = groups
    end
    if grid ~= nil then
        publisher.options.showgrid = grid
    end
    if gridallocation ~= nil then
        publisher.options.showgridallocation = gridallocation
    end
    if hyphenation ~= nil then
        publisher.options.showhyphenation = hyphenation
    end
    if kerning ~= nil then
        publisher.options.showkerning = kerning
    end
    if objects ~= nil then
        publisher.options.showobjects = objects
    end
    if verbose ~= nil then
        publisher.options.trace = verbose
    end
    if textformat ~= nil then
        publisher.options.showtextformat = textformat
    end
    if dumpstructtree ~= nil then
        publisher.options.dumpstructtree = dumpstructtree
    end
    if dumpformfields ~= nil then
        publisher.options.dumpformfields = dumpformfields
    end
    if gridlocation ~= nil then
        if gridlocation == "foreground" or gridlocation == "background" then
            publisher.options.gridlocation = gridlocation
        else
            main.log("warn", string.format("Grid location %s unknown", gridlocation))
        end
    end
end

-- Text
-- ----
-- Text is currently the only function / command that implements the pull-interface defined by output.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.text(layoutxml, dataxml)
    local colorname = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "color", "string", "black")
    local fontname = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "fontface", "string")
    local fontfamilyname =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "fontfamily", "string", fontname)
    local language_name = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "language", "string")
    local textformat = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "textformat", "string", "text")
    if fontname then
        main.log("warn", "Text/fontface is deprecated and will be removed in version 5. Please use fontfamily instead")
    end

    local colorindex
    if colorname then
        if not colors_module.colors[colorname] then
            main.log("error", "Color is not defined", "name", tostring(colorname))
        else
            colorindex = colors_module.colors[colorname].index
        end
    end
    local save_color = publisher.current_fgcolor
    publisher.current_fgcolor = colorindex
    -- Like in Textblock, the language applies to all paragraphs inside.
    local save_languagecode = publisher.current_languagecode
    if language_name then
        publisher.current_languagecode = publisher.language.get_languagecode(language_name)
    end
    -- The paragraphs inside use the font family as base for CSS
    -- font properties.
    if not fontfamilyname then
        fontfamilyname = "text"
    end
    local fontfamily = publisher.fonts.lookup_fontfamily_name_number[fontfamilyname]
    if fontfamily == nil then
        main.log("error", string.format("Fontfamily %q not found.", fontfamilyname or "???"))
        fontfamily = 1
    end
    local save_fontfamily = publisher.current_fontfamily
    publisher.current_fontfamily = fontfamily
    local tab = publisher.dispatch.dispatch(layoutxml, dataxml)
    publisher.current_languagecode = save_languagecode
    publisher.current_fgcolor = save_color

    local objects = {}
    for _, j in ipairs(tab) do
        local eltname = publisher.xml_helpers.elementname(j)
        local contents = publisher.xml_helpers.element_contents(j)
        if eltname == "Paragraph" then
            objects[#objects + 1] = contents
        elseif eltname == "Par" then
            objects[#objects + 1] = contents
        elseif eltname == "Image" then
            local a = publisher.par:new(nil, "text")
            local c = contents[1]
            node.set_attribute(c, publisher.att_dontadjustlineheight, 1)
            a:append(c)
            objects[#objects + 1] = a
        elseif eltname == "Ul" or eltname == "Ol" then
            for _, w in ipairs(contents) do
                objects[#objects + 1] = w
            end
        elseif eltname == "Text" then
            assert(false)
        elseif eltname == "Action" then
            objects[#objects + 1] = contents
        elseif eltname == "Mark" then
            objects[#objects + 1] = mark_to_par(contents)
        elseif eltname == "Bookmark" then
            objects[#objects + 1] = contents
        elseif eltname == "HTML" then
            for i = 1, #contents do
                objects[#objects + 1] = contents[i]
            end
        else
            main.log("info", "Unknown element in Text", "eltname", eltname or "?")
        end
    end
    tab = objects
    tab = publisher.flatten_boxes(tab)

    -- pull returns 'obj', 'state', 'more_to_follow'

    -- pull() gets called whenever we want to fill an area (perhaps the whole page).
    -- We get the height (parameter.maxheight) and the width (parameter.width)
    -- of the area to be filled.
    local cg = assert(publisher.current_grid)
    tab.pull = function(parameter, state)
        parameter.fontfamily = fontfamily
        parameter.textformat = publisher.textformats[textformat]
        -- When pull is called the first time the state is not set yet.
        -- Currently we format all sub-objects (paragraphs),
        -- add them into the "object list" (state.objects) and
        -- call vsplit on the object list.
        if not state then
            state = {}
            local stateobjects = {}
            state.total_height = 0
            state.objects = stateobjects
            local obj
            local extra_accumulated = 0
            for i = 1, #tab do
                local contents = tab[i]
                local dont_format
                if node.is_node(contents.nodelist) then
                    dont_format = node.has_attribute(contents.nodelist, publisher.att_dont_format)
                end
                if dont_format == 1 then
                    obj = node.vpack(contents.nodelist)
                else
                    -- contents.nodelist = publisher.set_color_if_necessary(contents.nodelist,colorindex)
                    -- publisher.set_fontfamily_if_necessary(contents.nodelist,fontfamily)
                    obj = contents:format(parameter.width, parameter, dataxml)
                end
                stateobjects[#stateobjects + 1] = obj
                local ht_rows, extra =
                    cg:height_in_gridcells_sp(obj.height + obj.depth + extra_accumulated, { extrathreshold = -100 })
                extra_accumulated = extra
                local overshoot = cg:advance_cursor(ht_rows, parameter.area)
                if overshoot > 0 then
                    if cg:number_of_frames(parameter.area) > cg:framenumber(parameter.area) then
                        cg:advance_cursor(overshoot, parameter.area)
                    elseif publisher.pages[cg.pagenumber + 1] then
                        -- FIXME: it could be that the advance_cursor is so large that it should
                        -- get to some future page..
                        local next_page_grid = publisher.pages[cg.pagenumber + 1].grid
                        next_page_grid:advance_cursor(overshoot, parameter.area)
                    end
                end
            end
        end

        if #state.objects > 0 then
            -- Check if page already has content (for break-before: page logic)
            local current_row = cg:current_row(parameter.area) or 1
            parameter.page_has_content = (current_row > 1)
            local remaining_before = 0
            for ri = 1, #state.objects do
                remaining_before = remaining_before + (state.objects[ri].height or 0) + (state.objects[ri].depth or 0)
            end
            local obj1, obj2 = publisher.page_helpers.vsplit(state.objects, parameter)
            local remaining_after = 0
            for ri = 1, #state.objects do
                remaining_after = remaining_after + (state.objects[ri].height or 0) + (state.objects[ri].depth or 0)
            end
            -- Detect a genuine infinite loop. Comparing node references alone is
            -- unreliable: LuaTeX recycles freed node memory, so the freshly built
            -- page box can reuse the pointer of an already-output box and compare
            -- equal even though real progress was made (false positive). Only treat
            -- it as a loop when no vertical progress was made either, i.e. the
            -- remaining material did not shrink.
            if state.prevobj1 == obj1 and remaining_after >= remaining_before then
                main.log(
                    "error",
                    "Output loop detected in vsplit: Object cannot be placed and would cause infinite loop. Some objects are discarded from the output. This usually happens when content (e.g., a table with ht_max set too high) cannot be split properly. Consider reducing table size or using a more conservative ht_max value (e.g., 550pt)."
                )
                state.objects = {}
                return obj1, state, false
            end
            if obj2 then
                state.split = obj2
                return obj1, state, false
            else
                state.prevobj1 = obj1
                return obj1, state, #state.objects > 0
            end
        else
            return nil, nil, false
        end
    end
    publisher.current_fontfamily = save_fontfamily
    return tab
end

-- Textblock
-- ---------
-- A rectangular block of text. Return a vertical nodelist.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.textblock(layoutxml, dataxml)
    local fontfamily
    local angle = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "angle", "number")
    local colorname = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "color", "string")
    local columns = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "columns", "number")
    local columndistance = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "columndistance", "string")
    local fontname = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "fontface", "string")
    local fontfamilyname =
        publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "fontfamily", "string", fontname)
    local language_name = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "language", "string")
    local minheight = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "minheight", "height_sp")
    local textformat = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "textformat", "string")
    local width = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "width", "length_sp")
    -- CSS: values in `css` take precedence over the attributes (see css.lua)
    local css = publisher.css:style({
        color = colorname ~= nil,
        fontfamily = fontfamilyname ~= nil or fontname ~= nil,
        textformat = textformat ~= nil,
    })
    colorname = css.color or colorname or "black"
    textformat = textformat or "text"
    columns = columns or tonumber(css["column-count"])
    if fontname then
        main.log(
            "warn",
            "Textblock/fontface is deprecated and will be removed in version 5. Please use fontfamily instead"
        )
    end

    if publisher.current_group and not width then
        main.log("warn", "Textblock: width not set, but within a group. Expect strange results.")
    end
    local save_width
    save_width = dataxml.vars["__maxwidth"]
    if not width and css.width then
        local pct = string.match(css.width, "^([%d.]+)%%$")
        if pct and save_width then
            width = math.round(save_width * tonumber(pct) / 100)
        else
            width = publisher.cssstyle.length_sp(css.width, publisher.cssstyle.fontsize_of(nil))
        end
    end
    width = width or save_width
    dataxml.vars["__maxwidth"] = width
    if not width then
        main.log("error", "Can't evaluate width in textblock")
        local rule =
            publisher.nodes.add_rule(nil, "head", { height = 100 * 2 ^ 16, width = 100 * 2 ^ 16 }, "width error")
        local v = node.vpack(rule)
        return v
    end

    if textformat and not publisher.textformats[textformat] then
        main.log("error", string.format("Textblock: textformat %q unknown", tostring(textformat)))
    end

    publisher.intextblockcontext = publisher.intextblockcontext + 1

    columns = columns or 1
    if not columndistance then
        columndistance = css["column-gap"] or "3mm"
    end
    if tonumber(columndistance) then
        columndistance = publisher.current_grid.gridwidth * columndistance
    else
        columndistance = tex.sp(columndistance)
    end

    if not fontfamilyname then
        fontfamilyname = "text"
    end
    fontfamily = publisher.fonts.lookup_fontfamily_name_number[fontfamilyname]
    if fontfamily == nil then
        main.log("error", string.format("Fontfamily %q not found.", fontfamilyname or "???"))
        fontfamily = 1
    end
    fontfamily = publisher.cssstyle.inherit_fontfamily(css, fontfamily)
    local fontsize = publisher.cssstyle.fontsize_of(fontfamily)
    local tf = publisher.textformats[textformat]
    local tffields = publisher.cssstyle.textformat_fields(css, fontsize, true)
    if tffields then
        tf = publisher.cssstyle.derive_textformat(tf, tffields)
    end

    local save_fontfamily = publisher.current_fontfamily
    publisher.current_fontfamily = fontfamily

    local colorindex
    if colorname then
        if not colors_module.colors[colorname] then
            main.log("error", "Color is not defined", "name", tostring(colorname))
        else
            colorindex = colors_module.colors[colorname].index
        end
    end

    -- The language applies to all paragraphs inside, also within ForAll,
    -- Switch and the like, so it is kept in publisher.current_languagecode
    -- while the children are dispatched.
    local save_languagecode = publisher.current_languagecode
    if language_name then
        publisher.current_languagecode = publisher.language.get_languagecode(language_name)
    end

    local width_sp = width

    local objects, nodes = {}, {}
    local nodelist

    local save_color
    if colorname then
        save_color = publisher.current_fgcolor
        publisher.current_fgcolor = colorindex
    end

    local options = {
        color = colorindex,
        fontfamily = fontfamily,
        textformat = tf,
    }

    local tab = publisher.dispatch.dispatch(layoutxml, dataxml, options)
    publisher.current_languagecode = save_languagecode
    if colorname then
        publisher.current_fgcolor = save_color
    end

    for _, j in ipairs(tab) do
        local eltname = publisher.xml_helpers.elementname(j)
        local contents = publisher.xml_helpers.element_contents(j)
        if eltname == "Paragraph" then
            objects[#objects + 1] = contents
        elseif eltname == "Par" then
            objects[#objects + 1] = contents
        elseif eltname == "Ul" or eltname == "Ol" then
            for _, w in ipairs(contents) do
                objects[#objects + 1] = w
            end
        elseif eltname == "Action" then
            objects[#objects + 1] = contents
        elseif eltname == "Mark" then
            objects[#objects + 1] = mark_to_par(contents)
        elseif eltname == "Bookmark" then
            objects[#objects + 1] = contents
        elseif eltname == "HTML" then
            for c = 1, #contents do
                local par = contents[c]
                objects[#objects + 1] = par
            end
        end
    end

    if columns > 1 then
        width_sp = math.floor((width_sp - columndistance * (columns - 1)) / columns)
    end

    for _, paragraph in ipairs(objects) do
        if paragraph.id == publisher.whatsit_node then
            -- todo: document how this can be!
            nodes[#nodes + 1] = paragraph
        elseif paragraph.nodelist then
            nodelist = paragraph.nodelist
            local tmp = node.has_attribute(nodelist, publisher.att_dont_format)
            if tmp ~= 1 then
                publisher.nodes.set_fontfamily_if_necessary(nodelist, fontfamily)
                paragraph.nodelist = publisher.nodes.set_color_if_necessary(nodelist, colorindex)
                node.slide(nodelist)
                nodelist = paragraph:format(width_sp, { textformat = tf }, dataxml)
            end

            nodes[#nodes + 1] = nodelist
        else
            -- new <Par> mode
            local fmt = paragraph:format(width_sp, options, dataxml)
            if publisher.options.format == "PDF/UA" then
                publisher.attribute_helpers.setprop(fmt, "role", paragraph.role)
                local parent = paragraph.parent or "doc"
                publisher.attribute_helpers.setprop(fmt, "parentid", parent)
                publisher.attribute_helpers.setprop(fmt, "rolecounter", paragraph.rolecounter)
                publisher.attribute_helpers.setprop(fmt, "id", paragraph.id)
                publisher.attribute_helpers.setprop(fmt, "strutpos", paragraph.strutpos)
                publisher.attribute_helpers.setprop(fmt, "actualtext", paragraph.actualtext)
                node.set_attribute(fmt, publisher.att_role, paragraph.role)
            end
            table.insert(nodes, fmt)
        end
    end

    if #objects == 0 then
        main.log("warn", "Textblock: no objects found", lineinfo(layoutxml))
        local vrule = { width = 10 * 2 ^ 16, height = -1073741824 }
        nodes[1] = publisher.nodes.add_rule(nil, "head", vrule, "empty textblock")
    end

    -- Multi column typesetting
    if columns > 1 then
        local rows = {}
        local number_of_rows = 0
        local new_nodes = {}
        for i = 1, #nodes do
            for n in node.traverse_id(publisher.hlist_node, nodes[i].list) do
                number_of_rows = number_of_rows + 1
                rows[number_of_rows] = node.vpack(node.copy(n))
            end
        end

        local rows_in_multicolumn = math.ceil(number_of_rows / columns)
        for i = 1, rows_in_multicolumn do
            local current_row, hbox_current_row
            hbox_current_row = rows[i] -- first column
            local tail = hbox_current_row
            for j = 2, columns do -- second and following columns
                local g1 = set_glue(nil, { width = columndistance })
                tail.next = g1
                g1.prev = tail
                current_row = (j - 1) * rows_in_multicolumn + i
                if current_row <= number_of_rows then
                    tail = rows[current_row]
                    g1.next = tail
                    tail.prev = g1
                end
            end
            tail.next = nil
            local tmp = node.hpack(hbox_current_row)
            publisher.attribute_helpers.setprop(tmp, "origin", "columns > 1")
            new_nodes[#new_nodes + 1] = tmp
        end
        nodes = new_nodes
    end

    local tail
    for i = 2, #nodes do
        tail = node.tail(nodes[i - 1])
        tail.next = nodes[i]
        nodes[i].prev = tail
    end

    nodelist = node.vpack(nodes[1])
    if angle then
        nodelist = publisher.drawing.rotate_textblock(nodelist, angle)
    end

    publisher.current_fontfamily = save_fontfamily
    dataxml.vars["__maxwidth"] = save_width
    publisher.intextblockcontext = publisher.intextblockcontext - 1
    if minheight then
        nodelist.height = math.max(nodelist.height + nodelist.depth, minheight)
        nodelist.depth = 0
    end
    return nodelist
end

-- Underline
-- ---------
-- Underline text. This is done by setting the `att_underline` attribute and in the "finalizer"
-- drawing a line underneath the text.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.underline(layoutxml, dataxml)
    local dashed = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "dashed", "boolean")

    local css_rules, css_important = publisher.css:rules()
    if dashed == nil or css_important["border-bottom-style"] then
        dashed = (css_rules["border-bottom-style"] == "dashed")
    end

    local p = publisher.par:new(nil, "underline")
    local tds = "solid"
    if dashed then
        tds = "dashed"
    end

    local tab = publisher.dispatch.dispatch(layoutxml, dataxml)

    for _, j in ipairs(tab) do
        local c = publisher.xml_helpers.element_contents(j)
        p:append(c, { textdecorationline = "underline", textdecorationstyle = tds })
    end
    return p
end

-- Unordered list (`<Ul>`)
-- ------------------
-- A list with bullet points.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.ul(layoutxml, dataxml)
    return list_common(layoutxml, dataxml, "ul")
end

-- Until
-- -----
-- A repeat .. until loop. Use the condition in `test` to determine if the loop should exit
---@param layoutxml table
---@param dataxml table
---@return any
function commands.until_do(layoutxml, dataxml)
    local test = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "test", "string")
    assert(test)
    repeat
        publisher.dispatch.dispatch(layoutxml, dataxml)
        local seq, msg = dataxml:eval(test)
        if msg then
            main.log("error", msg)
            break
        end
        local tf = publisher.xpath.boolean_value(seq)
    until tf
end

-- URL
-- ---
-- Format the current URL. It should make the URL active.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.url(layoutxml, dataxml)
    local a = publisher.par:new(nil, "URL")
    local strings = {}
    local tab = publisher.dispatch.dispatch(layoutxml, dataxml)
    for i = 1, #tab do
        local contents = publisher.xml_helpers.element_contents(tab[i])
        local eltname = publisher.xml_helpers.elementname(tab[i])
        if eltname == "Value" and type(contents) == "table" then
            strings[#strings + 1] = publisher.xml_helpers.xml_stringvalue(contents)
        elseif eltname == "Formfield" then
            main.log("warn", "URL: form fields inside URL are ignored", publisher.lineinfo())
        end
    end
    local str = table.concat(strings)
    local urlnodes = publisher.nodes.mknodes(str)
    a:append(publisher.nodes.break_url(urlnodes))
    return a
end

-- Value
-- -----
-- Get the value of an xpath expression (attribute `select`) or of the literal string.
---@param layoutxml table
---@param dataxml table
---@return any
function commands.value(layoutxml, dataxml)
    local selection
    selection = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "select", "rawstring")
    local tab
    if selection then
        local ret = {}
        local seq, msg = dataxml:eval(selection)
        if msg then
            main.log("error", "xpath error", "message", msg)
            return
        end
        if seq then
            if seq.raw == true then
                return seq
            else
                for i = 1, #seq do
                    ret[#ret + 1] = seq[i]
                end
            end
        end
        return ret
    else
        -- Change all br elements to \n
        for i = 1, #layoutxml do
            if type(layoutxml[i]) == "table" and string.match(layoutxml[i][".__local_name"], "^[bB][rR]$") then
                layoutxml[i] = "\n"
            end
        end
        tab = table.concat(layoutxml)
    end
    return tab
end

-- VSpace
-- ------
-- Create a vertical space that stretches up to infinity
---@param layoutxml table
---@param dataxml table
---@return any
function commands.vspace(layoutxml, dataxml)
    local height = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "height", "height_sp")
    local minheight = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "minheight", "height_sp")

    local n
    if height == nil then
        n = set_glue(nil, { width = minheight or 0, stretch = 2 ^ 16, stretch_order = 3 })
    else
        n = set_glue(nil, { width = tonumber(height) })
    end

    publisher.attribute_helpers.setprop(n, "origin", "vspace")
    return n
end

-- While
-- -----
-- A while loop. Use the condition in `test` to determine if the loop should be entered
---@param layoutxml table
---@param dataxml table
---@return any
function commands.while_do(layoutxml, dataxml)
    local test = publisher.attribute_helpers.read_attribute(layoutxml, dataxml, "test", "string")
    assert(test)
    while true do
        local seq, msg = dataxml:eval(test)
        if msg then
            main.log("error", msg)
            break
        end
        local tf = publisher.xpath.boolean_value(seq)
        if not tf then
            break
        end
        publisher.dispatch.dispatch(layoutxml, dataxml)
    end
end

file_end("commands.lua")
return commands
