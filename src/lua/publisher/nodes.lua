-- Node creation, paragraph layout, line breaking and related helpers.
--
--  nodes.lua
--  speedata publisher
--
--  For a list of authors see `git blame'
--  See file COPYING in the root directory for license info.

file_start("nodes.lua")

local publisher = require("publisher")

---@class nodes_module
local M = {}

local fonts = require("publisher.fonts")
local fontloader = require("fonts.fontloader")
local colors_module = require("publisher.colors")
local links_module = require("publisher.links")
require("par")

local html = require("html")

-- node.direct API locals for hot loops
local d = node.direct
local d_todirect = d.todirect
local d_tonode = d.tonode
local d_getnext = d.getnext
local d_getid = d.getid
local d_new = d.new
local d_setkern = d.setkern
local d_insert_before = d.insert_before
local d_has_attribute = d.has_attribute
local d_set_attribute = d.set_attribute
local d_getproperty = d.getproperty
local d_setproperty = d.setproperty
local d_setfield = d.setfield
local d_getfield = d.getfield
local d_setlink = d.setlink
local d_getlist = d.getlist
local d_dimensions = d.dimensions

-- Hot-path locals to avoid repeated global lookups
local attribute_name_number_map = publisher.attribute_name_number
local attributes_map = publisher.attributes

-- Pre-resolved attribute numbers for hot loops
local att_fontfamily = attribute_name_number_map["fontfamily"]
local att_color = attribute_name_number_map["color"]
local att_bgcolor = attribute_name_number_map["background-color"]
local att_bgpadtop = attribute_name_number_map["bgpaddingtop"]
local att_bgpadbot = attribute_name_number_map["bgpaddingbottom"]
local att_hyperlink = attribute_name_number_map["hyperlink"]
local att_spaceglue = attribute_name_number_map["spaceglue"]
local att_newline = attribute_name_number_map["newline"]
local att_fontstyle = attribute_name_number_map["font-style"]
local att_fontweight = attribute_name_number_map["font-weight"]
local att_td_line = attribute_name_number_map["text-decoration-line"]
local att_td_style = attribute_name_number_map["text-decoration-style"]
local att_td_color = attribute_name_number_map["text-decoration-color"]
local att_verticalalign = attribute_name_number_map["vertical-align"]

-- Pre-resolved table-valued attribute indices (reverse lookup: string -> index)
---@param attname string Name of an array-valued attribute in `publisher.attributes`.
---@return table<string, integer> lookup
local function attribute_value_indices(attname)
    local values = attributes_map[attname]
    assert(type(values) == "table")
    local t = {}
    for i, v in ipairs(values) do
        t[v] = i
    end
    return t
end
local attval_fontstyle = attribute_value_indices("font-style")
local attval_fontweight = attribute_value_indices("font-weight")
local attval_td_line = attribute_value_indices("text-decoration-line")
local attval_td_style = attribute_value_indices("text-decoration-style")
local attval_verticalalign = attribute_value_indices("vertical-align")

-- Dispatches a parsed CSS+HTML tree (`elt.typ == "csshtmltree"`) to
-- `html.parse_html_new`, providing the runtime environment.
---@param elt table HTML element with `typ` field.
---@param parameter? table Per-call parameters forwarded to the parser.
---@param data table Data XML context.
---@return any rendered The result of `html.parse_html_new`.
function M.parse_html(elt, parameter, data)
    parameter = parameter or {}

    if elt.typ == "csshtmltree" then
        return html.parse_html_new(elt, parameter, data)
    else
        main.log("error", "This should not happen (parse_html)")
    end
end

-- Walks a node list and inserts the non-moving whatsits (color stacks,
-- hyperlink starts/stops, struct destinations, MetaPost graphics)
-- needed to render attributes that were attached to nodes earlier.
-- Recurses into hlists/vlists.
---@param head Node Head of the node list.
---@param parent Node? Parent hlist/vlist (nil at the top).
---@param blockinline "horizontal"|"vertical" Layout direction of the list.
---@param curx integer Cursor X in sp (used for absolute placement).
---@param cury integer Cursor Y in sp.
---@param pagewidth integer
---@param pageheight integer
---@return table[] rules Each entry is `{x_sp, y_sp, pdf_instructions}`.
function M.insert_nonmoving_whatsits(head, parent, blockinline, curx, cury, pagewidth, pageheight)
    local insert_nm = M.insert_nonmoving_whatsits
    local setp = publisher.attribute_helpers.setprop
    local set_attrs = publisher.attribute_helpers.set_attributes
    local default_stack = publisher.defaultcolorstack
    local opt_format = publisher.options.format
    local links_annotation_data = links_module.annotation_data
    local node_new = node.new
    local node_insert_before = node.insert_before
    local node_insert_after = node.insert_after
    local node_set_attr = node.set_attribute
    local attr_num_color = attribute_name_number_map["color"]
    local attr_num_hyperlink = attribute_name_number_map["hyperlink"]
    local roles_lookup = publisher.roles_a
    local pdf_reserveobj = pdf.reserveobj
    local attr_table_reuse = {}
    local colors = colors_module.colors
    local colorname_table = colors_module.colortable
    local node_has_attribute = node.has_attribute
    local node_getproperty = node.getproperty
    if not head then
        return {}
    end
    local fun
    local prev_hyperlink, prev_fgcolor, prev_role, prev_rc
    local nonextnode = false
    local role_closed = false
    local linklevel = 0
    local rules = {}
    while head do
        local head_props = node_getproperty(head)
        local head_props_t = head_props and type(head_props) == "table" and head_props or nil
        -- what is subtype 1?
        if head.id == publisher.hlist_node and head.subtype == 1 then
            local r = insert_nm(head.list, head, "horizontal", curx, cury, pagewidth, pageheight)
            for _, rule in ipairs(r) do
                rules[#rules + 1] = rule
            end
            if blockinline == "vertical" then
                cury = cury + head.height + head.depth
            else
                curx = curx + head.width
            end
        elseif head.id == publisher.hlist_node or head.id == publisher.vlist_node then
            -- Check if this is a paragraph vlist from par:format with no features that need processing
            local skip_descent = false
            if head.id == publisher.vlist_node then
                if
                    head_props_t
                    and head_props_t.origin == "par:format"
                    and not head_props_t.has_color
                    and not head_props_t.has_hyperlink
                    and not head_props_t.has_role
                    and not head_props_t.has_special_nodes
                then
                    skip_descent = true
                end
            end
            if not skip_descent then
                if head.id == publisher.hlist_node then
                    local r = insert_nm(head.list, head, "horizontal", curx, cury, pagewidth, pageheight)
                    for _, rule in ipairs(r) do
                        rules[#rules + 1] = rule
                    end
                else
                    local r = insert_nm(head.list, head, "vertical", curx, cury, pagewidth, pageheight)
                    for _, rule in ipairs(r) do
                        rules[#rules + 1] = rule
                    end
                end
            end
            if blockinline == "vertical" then
                cury = cury + head.height + head.depth
            else
                curx = curx + head.width
            end
        else
            if head.id == publisher.glue_node then
                local eff = head.width
                if parent then
                    if parent.glue_sign == 1 and head.stretch_order == parent.glue_order then
                        eff = eff + parent.glue_set * head.stretch
                    elseif parent.glue_sign == 2 and head.shrink_order == parent.glue_order then
                        eff = eff - parent.glue_set * head.shrink
                    end
                end
                if blockinline == "horizontal" then
                    curx = curx + eff
                else
                    cury = cury + eff
                end
            elseif head.id == publisher.rule_node then
                if head.subtype == 2 then
                    local left = curx
                    local bot = pageheight - cury - head.height
                    local right = head.width + curx
                    local top = pageheight - cury
                    setp(head, "bbox", { sp_to_bp(left), sp_to_bp(bot), sp_to_bp(right), sp_to_bp(top) })
                end
                if blockinline == "vertical" then
                    cury = cury + head.height + head.depth
                else
                    curx = curx + head.width
                end
            end

            local fgcolor = node_has_attribute(head, attr_num_color)
            -- Re-read properties if border/rule code may have created them
            if not head_props_t then
                head_props = node_getproperty(head)
                head_props_t = head_props and type(head_props) == "table" and head_props or nil
            end
            local transparency = head_props_t and head_props_t.opacity
            local bbox = head_props_t and head_props_t.bbox
            local hl = node_has_attribute(head, attr_num_hyperlink) or (head_props_t and head_props_t.hyperlink)
            local role, structelemobjnum, id, parentid, rc, actualtext, alttext, structchain, langtag
            if opt_format == "PDF/UA" and head_props_t then
                structchain = head_props_t.structchain
                actualtext = head_props_t.actualtext
                langtag = head_props_t.langtag
                alttext = head_props_t.alttext
                role = head_props_t.role
                structelemobjnum = head_props_t.structelemobjnum
                id = head_props_t.id
                parentid = head_props_t.parent
                rc = head_props_t.rolecounter
            end
            if head.id == publisher.glyph_node then
                if role and head.next and head.next.id == publisher.disc_node then
                    publisher.attribute_helpers.setprop(head.next, "role", role)
                    publisher.attribute_helpers.setprop(head.next, "parent", parentid)
                    publisher.attribute_helpers.setprop(head.next, "rolecounter", rc)
                end
            end

            -- Fast path: skip annotation work when no colors/links/roles/opacity are present
            local needs_annotations = fgcolor
                or prev_fgcolor
                or hl
                or prev_hyperlink
                or role
                or prev_role
                or transparency
            if needs_annotations then
                -- annotated (colored/linked/role-tagged) nodes always sit
                -- inside a box, so parent is set here
                ---@cast parent Node
                local insert_startlink = false
                local insert_endlink = false
                local endlink_after = false
                local insert_startcolor = false
                local insert_endcolor = false
                local insert_startrole = false
                local insert_endrole = false

                if fgcolor and head.next == nil then
                    -- at end insert endcolor if in color mode
                    if prev_fgcolor == nil then
                        insert_startcolor = true
                    end
                    insert_endcolor = true
                    prev_fgcolor = nil
                elseif fgcolor ~= prev_fgcolor then
                    -- 1: fgcolor nil and prev_fgcolor != nil
                    -- 2: fgcolor val and prev_fgcolor diff val
                    -- 3: fgcolor val and prev_fgcolor nil
                    if fgcolor == nil and prev_fgcolor then
                        -- 1
                        insert_endcolor = true
                    elseif fgcolor and prev_fgcolor then
                        -- 2
                        insert_endcolor = true
                        insert_startcolor = true
                    else
                        -- 3
                        insert_startcolor = true
                    end
                    prev_fgcolor = fgcolor
                end

                if
                    role
                    and (
                        head.next == nil
                        or head.next.id == publisher.vlist_node
                        or head.next.id == publisher.hlist_node
                    )
                then
                    -- at end insert endrole if in role mode
                    if prev_role == nil then
                        insert_startrole = true
                    end
                    insert_endrole = true
                    nonextnode = true
                    -- The marked content ends here. Text after a box (an
                    -- inline image or form field) starts a new one.
                    role_closed = true
                elseif role ~= prev_role or (role and rc ~= prev_rc) then
                    -- 1: role nil and prev_role != nil
                    -- 2: role val and prev_role diff val, or the same role
                    --    for a new element (two adjacent Spans)
                    -- 3: role val and prev_role nil
                    if role == nil and prev_role then
                        -- 1
                        insert_endrole = true
                    elseif role and prev_role then
                        -- 2
                        insert_endrole = true
                        insert_startrole = true
                    else
                        -- 3
                        insert_startrole = true
                    end
                end
                -- case 1: link ends at the end of the list
                --         this is due to a (line-) broken link
                --         => end link
                --  case 2: hyperlink value of the node changes
                --         either insert a start link or an end link marker
                if hl and head.next == nil and linklevel > 0 then
                    -- The link reaches the last node of this list, so head is
                    -- still part of the link. Close the link *after* head (like
                    -- the endcolor case below) instead of before it, otherwise
                    -- the last glyph drops out of the link area. This happens
                    -- for links packed tightly into a box (e.g. NoBreak), where
                    -- no trailing glue follows the final glyph.
                    insert_endlink = true
                    endlink_after = true
                    prev_hyperlink = nil
                elseif hl ~= prev_hyperlink then
                    if hl ~= nil then
                        insert_startlink = true
                        prev_hyperlink = hl
                    else
                        insert_endlink = true
                        prev_hyperlink = nil
                    end
                end
                if head.next == nil then
                    insert_startlink = false
                end
                if insert_endlink then
                    linklevel = linklevel - 1
                    local enl = node_new("whatsit", "pdf_end_link")
                    if endlink_after then
                        parent.head = node_insert_after(parent.head, head, enl)
                    else
                        parent.head = node_insert_before(parent.head, head, enl)
                    end
                    if insert_endrole then
                        local emc = node_new("whatsit", "pdf_literal")
                        emc.data = "EMC"
                        emc.mode = 1
                        setp(emc, "origin", "insert_endrole")
                        node_insert_after(parent.head, enl, emc)
                        insert_endrole = false
                        -- At the end of the list, the role is closed now.
                        -- The end link and the EMC after head must not
                        -- close it once more.
                        role_closed = endlink_after
                    end
                end
                if insert_startlink then
                    linklevel = linklevel + 1
                    -- 3 = user
                    local ai = publisher.structure_tree.get_action_node(3)
                    ai.data = links_annotation_data(publisher.options, assert(hl))
                    local stl = node_new("whatsit", "pdf_start_link")
                    stl.action = ai
                    stl.width = -1073741824
                    stl.height = -1073741824
                    stl.depth = -1073741824
                    stl.objnum = pdf_reserveobj()
                    parent.head = node_insert_before(parent.head, head, stl)
                    if insert_endrole then
                        local emc = node_new("whatsit", "pdf_literal")
                        emc.data = "EMC"
                        emc.mode = 1
                        setp(emc, "origin", "insert_endrole")
                        parent.head = node_insert_before(parent.head, stl, emc)
                        insert_endrole = false
                    end

                    if insert_startrole then
                        local bdc = node_new("whatsit", "pdf_literal")
                        node_set_attr(bdc, publisher.att_role, role)
                        setp(bdc, "parentid", parentid)
                        setp(bdc, "rolecounter", rc)
                        setp(bdc, "structchain", structchain)
                        setp(bdc, "id", id)
                        setp(bdc, "bbox", bbox)
                        setp(bdc, "actualtext", actualtext)
                        setp(bdc, "langtag", langtag)
                        setp(bdc, "origin", "insert_startrole")
                        setp(bdc, "structelemobjnum", structelemobjnum)
                        setp(bdc, "linkobjnum", stl.objnum)
                        bdc.data = ""
                        bdc.mode = 1
                        parent.head = node_insert_before(parent.head, stl, bdc)
                        head = assert(head.next)
                        insert_startrole = false
                    end
                end

                -- Lazy: only read full attribute table when color stacks need it
                local attr_table
                if insert_endcolor or insert_startcolor then
                    attr_table = publisher.attribute_helpers.get_attributes(head, attr_table_reuse)
                    attr_table_reuse = attr_table
                end
                -- Save original head for startcolor insertion, because
                -- endcolor processing may advance head past the colored node.
                local startcolor_before = head
                if insert_endcolor then
                    local colstop = node_new("whatsit", "pdf_colorstack")
                    set_attrs(colstop, attr_table)
                    colstop.data = ""
                    colstop.command = 2
                    colstop.stack = default_stack
                    setp(colstop, "origin", "setcolor")
                    if fgcolor and not prev_fgcolor then
                        parent.head = node_insert_after(parent.head, head, colstop)
                        head = assert(head.next)
                    else
                        parent.head = node_insert_before(parent.head, head, colstop)
                    end
                end
                if insert_startcolor then
                    local colstart = node_new("whatsit", "pdf_colorstack")
                    set_attrs(colstart, attr_table)
                    local colorname = colorname_table[fgcolor]
                    local colorentry = colors[colorname]
                    local col = colorentry.pdfstring
                    local alpha = colorentry.alpha
                    if alpha then
                        local thispage = publisher.pages[publisher.current_pagenumber]
                        thispage.transparenttext = thispage.transparenttext or {}
                        thispage.transparenttext[alpha] = true
                        col = col .. string.format("/TRP%d gs", alpha)
                    end
                    colstart.data = col
                    colstart.command = 1
                    colstart.stack = default_stack

                    setp(colstart, "origin", "setcolor")
                    parent.head = node_insert_before(parent.head, startcolor_before, colstart)
                end
                if insert_endrole then
                    local emc = node_new("whatsit", "pdf_literal")
                    emc.data = "EMC"
                    emc.mode = 1
                    setp(emc, "origin", "insert_endrole")
                    if nonextnode and prev_role then
                        parent.head = node_insert_after(parent.head, head, emc)
                        head = assert(head.next)
                    elseif prev_role then
                        parent.head = node_insert_before(parent.head, head, emc)
                    else
                        -- single item?
                        local bdc = node_new("whatsit", "pdf_literal")
                        node_set_attr(bdc, publisher.att_role, role)
                        setp(bdc, "parentid", parentid)
                        setp(bdc, "rolecounter", rc)
                        setp(bdc, "structchain", structchain)
                        setp(bdc, "bbox", bbox)
                        setp(bdc, "id", id)
                        setp(bdc, "actualtext", actualtext)
                        setp(bdc, "langtag", langtag)
                        setp(bdc, "alttext", alttext)
                        setp(bdc, "structelemobjnum", structelemobjnum)
                        setp(bdc, "rolename", tostring(roles_lookup[role]))
                        setp(bdc, "origin", "insert_startrole")
                        bdc.data = ""
                        bdc.mode = 1
                        parent.head = node_insert_before(parent.head, head, bdc)

                        parent.head = node_insert_after(parent.head, head, emc)
                        head = emc
                        insert_startrole = false
                    end
                end
                if insert_startrole then
                    local bdc = node_new("whatsit", "pdf_literal")
                    node_set_attr(bdc, publisher.att_role, role)
                    setp(bdc, "parentid", parentid)
                    setp(bdc, "rolecounter", rc)
                    setp(bdc, "structchain", structchain)
                    setp(bdc, "bbox", bbox)
                    setp(bdc, "id", id)
                    setp(bdc, "actualtext", actualtext)
                    setp(bdc, "langtag", langtag)
                    setp(bdc, "alttext", alttext)
                    setp(bdc, "structelemobjnum", structelemobjnum)
                    setp(bdc, "rolename", tostring(roles_lookup[role]))
                    setp(bdc, "origin", "insert_startrole")
                    bdc.data = ""
                    bdc.mode = 1
                    parent.head = node_insert_before(parent.head, head, bdc)
                end
                prev_role = role
                prev_rc = rc
                if role_closed then
                    prev_role = nil
                    prev_rc = nil
                    role_closed = false
                end

                if transparency then
                    local colstart = node_new("whatsit", "pdf_colorstack")
                    colstart.data = string.format("/TRP%d gs", transparency)
                    colstart.command = 1
                    colstart.stack = default_stack
                    -- Register on the page being shipped out. publisher.current_page
                    -- can point to a different page here (e.g. split tables).
                    local thispage = publisher.pages[publisher.current_pagenumber]
                    thispage.transparenttext = thispage.transparenttext or {}
                    thispage.transparenttext[transparency] = true

                    local colend = node_new("whatsit", "pdf_colorstack")
                    colend.command = 2
                    colend.stack = default_stack
                    parent.head = node_insert_before(parent.head, head, colstart)
                    node_insert_after(parent.head, head, colend)
                    head = assert(head.next)
                end
            end

            -- HTML inline border
            if head_props_t then
                if head_props_t.borderstart then
                    -- bordered nodes always sit inside a box, so parent is set here
                    ---@cast parent Node
                    -- the border ends after the node with the same id
                    local borderid = head_props_t.borderstart
                    local cur = head
                    local stop
                    while cur do
                        local cur_properties = node.getproperty(cur)
                        if cur_properties and cur_properties.borderend == borderid then
                            stop = cur.next
                            break
                        end
                        cur = cur.next
                    end
                    -- measure with the glue as set in the line
                    local gset, gsign, gorder = 0, 0, 0
                    if parent.id == publisher.hlist_node then
                        gset, gsign, gorder = parent.glue_set, parent.glue_sign, parent.glue_order
                    end
                    local wd, ht, dp
                    if stop then
                        wd, ht, dp = node.dimensions(gset, gsign, gorder, head, stop)
                    else
                        wd, ht, dp = node.dimensions(gset, gsign, gorder, head)
                    end
                    local boxnode = assert(publisher.htmlbox(blockinline, head, wd, ht, dp))
                    parent.head = node.insert_before(parent.head, head, boxnode)
                end
            end
            -- Now let's look at user defined whatsits, that are ment
            -- for markers, bookmarks etc.
            if head.id == publisher.whatsit_node then
                if head.subtype == publisher.user_defined_whatsit then
                    -- action
                    if head.user_id == publisher.user_defined_addtolist then
                        -- this part is obsolete (2.9.3)
                        -- the value is the index of the hash of user_defined_functions
                        fun = publisher.user_defined_functions[head.value]
                        fun()
                        -- use and forget
                        publisher.user_defined_functions[head.value] = nil
                    -- bookmark
                    elseif head.user_id == publisher.user_defined_bookmark then
                        local level, openclose, dest, str = string.match(head.value, "([^+]*)+([^+]*)+([^+]*)+(.*)")
                        level = tonumber(level)
                        local open_p
                        if openclose == "1" then
                            open_p = true
                        else
                            open_p = false
                        end
                        local i = 1
                        local current_bookmark_table = publisher.bookmarks -- level 1 == top level
                        -- create levels if necessary
                        while i < level do
                            if #current_bookmark_table == 0 then
                                current_bookmark_table[1] = { name = "", destination = "" }
                                main.log("error", string.format("No bookmark given for this level (%d)!", level))
                            end
                            current_bookmark_table = current_bookmark_table[#current_bookmark_table]
                            i = i + 1
                        end
                        current_bookmark_table[#current_bookmark_table + 1] =
                            { name = str, destination = dest, open = open_p }
                    elseif head.user_id == publisher.user_defined_mark then
                        local marker = head.value
                        publisher.markercount = publisher.markercount + 1
                        publisher.markers[marker] =
                            { page = publisher.current_pagenumber, count = publisher.markercount }
                    elseif head.user_id == publisher.user_defined_mark_append then
                        local marker = head.value
                        if publisher.markers[marker] == nil then
                            publisher.markers[marker] = { page = tostring(publisher.current_pagenumber) }
                        else
                            publisher.markers[marker]["page"] = tostring(publisher.markers[marker]["page"])
                                .. ","
                                .. tostring(publisher.current_pagenumber)
                        end
                    end
                elseif head.subtype == publisher.pdf_literal_whatsit then
                    local data = publisher.attribute_helpers.getprop(head, "data")
                    if data then
                        head.data = ""
                        rules[#rules + 1] = { curx, cury, data }
                    end
                end
            end
        end
        head = head.next
    end
    return rules
end

-- Returns the larger of two glue spec nodes by total natural width.
---@param a Node Glue spec.
---@param b Node Glue spec.
---@return Node larger
function M.bigger_glue_spec(a, b)
    if a.stretch_order > b.stretch_order then
        return a
    end
    if b.stretch_order > a.stretch_order then
        return b
    end
    if a.stretch > b.stretch then
        return a
    end
    if b.stretch > a.stretch then
        return b
    end
    if a.width > b.width then
        return a
    else
        return b
    end
end

-- TODO: this function is partially broken / unfinished. Compare with
-- M.newline below: that one initialises `list, cur = dummypenalty,
-- dummypenalty` and then builds a real chain (penalty → strut → glue →
-- penalty). short_newline creates a dummypenalty but never uses it; the
-- M.add_rule(nil, "tail", ...) call discards its return value and has
-- no observable effect; node.insert_after(nil, nil, g) effectively
-- returns just `g`. So this function currently degenerates to "return
-- a single glue". QA passes today, so the simple-glue behaviour is what
-- callers (html.lua's <br> in horizontal mode) expect — but the dead
-- bookkeeping should be cleaned up or the function should be
-- reimplemented properly.
-- Returns a glue node tagged with `att_newline` that breaks the line
-- without adding the full baseline skip.
---@param fam integer Font family number.
---@return Node head
---@return Node tail
function M.short_newline(fam)
    local strutheight = fonts.lookup_fontfamily_number_instance[fam].baselineskip
    local dummypenalty
    dummypenalty = node.new("penalty")
    dummypenalty.penalty = 10000
    node.set_attribute(dummypenalty, att_newline, 1)

    -- luacheck: push ignore 321
    local list, cur
    M.add_rule(list, "tail", { height = 0.75 * strutheight, depth = 0.25 * strutheight, width = 0 }, "short_newline")
    local g = set_glue(nil, {}, "short_newline")
    list, cur = node.insert_after(list, node.tail(list), g)
    -- luacheck: pop
    return list, cur
end

-- Returns a penalty/strut/glue chain that forces a line break and applies
-- the family's baseline skip on the next line.
---@param fam integer Font family number.
---@return Node head
---@return Node tail
function M.newline(fam)
    local strutheight = fonts.lookup_fontfamily_number_instance[fam].baselineskip
    local dummypenalty
    dummypenalty = node.new("penalty")
    dummypenalty.penalty = 10000
    node.set_attribute(dummypenalty, att_newline, 1)

    local list, cur
    list, cur = dummypenalty, dummypenalty

    local strut = node.new(publisher.rule_node)
    -- set to 60000 for example for debugging
    strut.width = 0
    strut.height = strutheight * 0.75
    strut.depth = strutheight * 0.25
    list, cur = node.insert_after(list, cur, strut)

    local p1, g, p2
    p1 = node.new("penalty")
    p1.penalty = 10000
    g = set_glue(nil, { stretch = 2 ^ 16, stretch_order = 2 })
    p2 = node.new("penalty")
    p2.penalty = -10000
    node.set_attribute(p1, att_newline, 1)
    node.set_attribute(p2, att_newline, 1)
    node.set_attribute(g, att_newline, 1)
    -- important for empty lines (adjustlineheight)
    node.set_attribute(p1, att_fontfamily, fam)
    list, cur = node.insert_after(list, cur, p1)
    list, cur = node.insert_after(list, cur, g)
    list, cur = node.insert_after(list, cur, p2)
    -- add glue so next word can hyphenate (#274)
    g = set_glue(nil, {})
    list, cur = node.insert_after(list, cur, g)
    return list, cur
end

-- Remove the first \n in a paragraph value table. See #132
-- Removes leading whitespace-only entries from a paragraph table.
---@param tbl table Paragraph table (array of segments).
---@param keeptabs? boolean Keep leading tabs (tab stops).
---@return boolean? done True when a segment was cleaned.
function M.remove_first_whitespace(tbl, keeptabs)
    local pattern = keeptabs and "^\n*(.-)$" or "^[\n\t]*(.-)$"
    if publisher.xpath.is_attribute(tbl) then
        tbl.value = string.gsub(tbl.value, pattern, "%1")
        return true
    end
    for i = 1, #tbl do
        if type(tbl[i]) == "string" then
            tbl[i] = string.gsub(tbl[i], pattern, "%1")
            return true
        end
        if type(tbl[i]) == "table" then
            local ret
            if tbl[i].contents and type(tbl[i].contents) == "table" then
                ret = M.remove_first_whitespace(tbl[i].contents, keeptabs)
            else
                ret = M.remove_first_whitespace(tbl[i], keeptabs)
            end
            if ret then
                return true
            end
        end
    end
end

-- Remove the final \n in a paragraph value table. See #132
-- Removes trailing whitespace-only entries from a paragraph table.
---@param tbl table Paragraph table.
---@param keeptabs? boolean Keep trailing tabs (tab stops).
---@return boolean? done True when a segment was cleaned.
function M.remove_last_whitespace(tbl, keeptabs)
    local pattern = keeptabs and "^(.-)\n*$" or "^(.-)[\n\t]*$"
    -- with tab stops, a string of tabs is content (e.g. a line of leaders)
    local blank = keeptabs and "^[^%S\t]*$" or "^%s*$"
    for i = #tbl, 1, -1 do
        if type(tbl[i]) == "string" then
            if string.match(tbl[i], blank) then
                table.remove(tbl, i)
            else
                tbl[i] = string.gsub(tbl[i], pattern, "%1")
            end
            return true
        end
        if type(tbl[i]) == "table" then
            local ret
            if tbl[i].contents and type(tbl[i].contents) == "table" then
                ret = M.remove_last_whitespace(tbl[i].contents, keeptabs)
            else
                local tic = tbl[i].contents
                -- the last contents could be an image for example. See #342
                if type(tic) == "userdata" then
                    ret = true
                else
                    ret = M.remove_last_whitespace(tbl[i], keeptabs)
                end
            end
            return ret
        end
    end
end

-- Inserts a strut (zero-width box of font-height) at the head of the
-- node list to set its vertical extent.
---@param nodelist Node
---@param _where "head"|"tail" Unused; the strut is always added at the head.
---@param origin? string Origin tag for `setprop` (debugging).
---@return Node nodelist
function M.addstrut(nodelist, _where, origin)
    local strutheight = 0
    local head = nodelist
    while head do
        if head.id == publisher.hlist_node then
            strutheight = head.height
            if node.has_attribute(head, publisher.att_dont_format) then
                -- 0.25 is the depth of the line, and hopefully
                -- this is the highest thing in the line
                head.shift = 0.25 * head.height
            end
        end
        head = head.next
    end
    head = nodelist
    while head do
        if node.has_attribute(head, att_fontfamily) then
            break
        end
        head = head.next
    end
    local fontfamily

    if head == nil then
        fontfamily = nil
    else
        fontfamily = node.has_attribute(head, att_fontfamily)
    end
    if fontfamily == nil or fontfamily == 0 then
        fontfamily = fonts.lookup_fontfamily_name_number["text"]
    end

    local fi = fonts.lookup_fontfamily_number_instance[fontfamily]
    strutheight = math.max(fi.baselineskip, strutheight)
    -- for debugging purposes set width to 20000:
    local strut = M.add_rule(
        nodelist,
        "head",
        { height = 0.75 * strutheight, depth = 0.25 * strutheight, width = 0 },
        origin or "addstrut"
    )
    return strut
end

-- Viramas (canonical combining class 9). A half form or the upper part of
-- a consonant stack ends with one, so a cluster with several unmapped
-- glyphs is split after them.
local viramas = {
    [0x094D] = true,
    [0x09CD] = true,
    [0x0A4D] = true,
    [0x0ACD] = true,
    [0x0B4D] = true,
    [0x0BCD] = true,
    [0x0C4D] = true,
    [0x0CCD] = true,
    [0x0D3B] = true,
    [0x0D3C] = true,
    [0x0D4D] = true,
    [0x0DCA] = true,
    [0x0E3A] = true,
    [0x0EBA] = true,
    [0x0F84] = true,
    [0x1039] = true,
    [0x103A] = true,
    [0x1714] = true,
    [0x1715] = true,
    [0x1734] = true,
    [0x17D2] = true,
    [0x1A60] = true,
    [0x1B44] = true,
    [0x1BAA] = true,
    [0x1BAB] = true,
    [0x1BF2] = true,
    [0x1BF3] = true,
    [0xA806] = true,
    [0xA8C4] = true,
    [0xA953] = true,
    [0xA9C0] = true,
    [0xAAF6] = true,
    [0xABED] = true,
}

-- Canonical decompositions of the two-part vowel signs. HarfBuzz splits
-- them into glyphs on both sides of the consonant, and these glyphs map to
-- the parts.
local twopart_vowels = {
    [0x09CB] = { 0x09C7, 0x09BE },
    [0x09CC] = { 0x09C7, 0x09D7 },
    [0x0B48] = { 0x0B47, 0x0B56 },
    [0x0B4B] = { 0x0B47, 0x0B3E },
    [0x0B4C] = { 0x0B47, 0x0B57 },
    [0x0B94] = { 0x0B92, 0x0BD7 },
    [0x0BCA] = { 0x0BC6, 0x0BBE },
    [0x0BCB] = { 0x0BC7, 0x0BBE },
    [0x0BCC] = { 0x0BC6, 0x0BD7 },
    [0x0C48] = { 0x0C46, 0x0C56 },
    [0x0CC0] = { 0x0CBF, 0x0CD5 },
    [0x0CC7] = { 0x0CC6, 0x0CD5 },
    [0x0CC8] = { 0x0CC6, 0x0CD6 },
    [0x0CCA] = { 0x0CC6, 0x0CC2 },
    [0x0CCB] = { 0x0CC6, 0x0CC2, 0x0CD5 },
    [0x0D4A] = { 0x0D46, 0x0D3E },
    [0x0D4B] = { 0x0D47, 0x0D3E },
    [0x0D4C] = { 0x0D46, 0x0D57 },
    [0x0DDA] = { 0x0DD9, 0x0DCA },
    [0x0DDC] = { 0x0DD9, 0x0DCF },
    [0x0DDD] = { 0x0DD9, 0x0DCF, 0x0DCA },
    [0x0DDE] = { 0x0DD9, 0x0DDF },
    [0x1026] = { 0x1025, 0x102E },
}

-- Code points a glyph stands for in the text layer, nil if the font gives
-- none (no cmap entry and no usable glyph name).
---@param tbl table Font table.
---@param gid integer
---@return integer[]?
local function glyph_codepoints(tbl, gid)
    local learned = tbl.learned_tounicode
    if learned and learned[gid] then
        return learned[gid]
    end
    local uc = tbl.backmap[gid]
    local ch = uc and tbl.characters[uc]
    local tu = ch and ch.tounicode
    -- private use code points (BMP and planes 15 and 16) say nothing
    if type(tu) == "number" and not ((tu >= 0xE000 and tu <= 0xF8FF) or tu >= 0xF0000) then
        return { tu }
    end
    return nil
end

-- An empty glyph that a font maps to U+0000 and substitutes for a
-- character that a ligature takes in (Noto Indic fonts: Devanagari i-matra
-- + anusvara). It is left out of the node list (`hbglyphlist`), and its
-- character belongs to the ligature.
---@param tbl table Font table.
---@param glyph table HarfBuzz glyph.
---@return boolean
local function is_null_glyph(tbl, glyph)
    local gid = glyph.codepoint
    return gid ~= 0 and tbl.backmap[gid] == 0 and (glyph.x_advance or 0) == 0
end

-- Complex shaping (Arabic joining forms, Indic conjuncts, Hebrew mark
-- ligatures...) produces glyphs that are not in the font's cmap. Without a
-- ToUnicode entry, the text of these glyphs cannot be extracted from the
-- PDF, searched or read aloud. The shaping result tells which characters
-- each glyph belongs to (HarfBuzz clusters), so the mapping is taken from
-- there, once per glyph and font: the characters of a cluster minus those
-- of the mapped glyphs in it belong to the unmapped glyphs.
---@param tbl table Font table of `fontnumber`.
---@param fontnumber integer LuaTeX font id.
---@param glyphs table[] HarfBuzz glyphs in logical order (`codepoint` is the glyph id, `cluster` a byte offset).
---@param cluster table<integer, integer> Code point at each byte offset.
---@param strlen integer Length of the shaped string in bytes.
function M.learn_tounicode(tbl, fontnumber, glyphs, cluster, strlen)
    if not tbl or not tbl.backmap then
        return
    end
    -- group the glyphs by cluster, quick exit when all glyphs are mapped
    local groups = {}
    local starts = {}
    local needed = false
    for _, g in ipairs(glyphs) do
        local gid = g.codepoint
        if gid ~= 0 and gid ~= 65535 and g.cluster and not is_null_glyph(tbl, g) then
            local grp = groups[g.cluster]
            if not grp then
                grp = {}
                groups[g.cluster] = grp
                starts[#starts + 1] = g.cluster
            end
            grp[#grp + 1] = gid
            if not needed and not glyph_codepoints(tbl, gid) then
                needed = true
            end
        end
    end
    if not needed then
        return
    end
    -- Removed glyphs (ZWSP, joiners) leave the start of the next cluster
    -- free, so the clusters that have no glyph also end a cluster.
    local allstarts = {}
    for _, g in ipairs(glyphs) do
        if g.cluster and not is_null_glyph(tbl, g) then
            allstarts[g.cluster] = true
        end
    end
    local sorted = {}
    for c in pairs(allstarts) do
        sorted[#sorted + 1] = c
    end
    table.sort(sorted)
    local clusterend = {}
    for i, c in ipairs(sorted) do
        clusterend[c] = sorted[i + 1] or strlen
    end

    local newglyphs
    for _, start in ipairs(starts) do
        local grp = groups[start]
        local unmapped = {}
        for _, gid in ipairs(grp) do
            if not glyph_codepoints(tbl, gid) then
                unmapped[#unmapped + 1] = gid
            end
        end
        if #unmapped > 0 then
            -- the characters of the cluster in logical order
            local remaining = {}
            for pos = start, clusterend[start] - 1 do
                local cp = cluster[pos]
                if cp then
                    local parts = twopart_vowels[cp]
                    if parts then
                        for _, p in ipairs(parts) do
                            remaining[#remaining + 1] = p
                        end
                    else
                        remaining[#remaining + 1] = cp
                    end
                end
            end
            -- the mapped glyphs take their characters
            for _, gid in ipairs(grp) do
                local cps = glyph_codepoints(tbl, gid)
                if cps then
                    for _, cp in ipairs(cps) do
                        for j = 1, #remaining do
                            if remaining[j] == cp then
                                table.remove(remaining, j)
                                break
                            end
                        end
                    end
                end
            end
            -- split into units ending with a virama, one for each unmapped
            -- glyph, the last glyph gets the rest
            local units = {}
            local unit = {}
            for j, cp in ipairs(remaining) do
                unit[#unit + 1] = cp
                if viramas[cp] and j < #remaining and #units < #unmapped - 1 then
                    units[#units + 1] = unit
                    unit = {}
                end
            end
            if #unit > 0 then
                units[#units + 1] = unit
            end
            tbl.learned_tounicode = tbl.learned_tounicode or {}
            for j, gid in ipairs(unmapped) do
                local cps = units[j]
                if cps and not tbl.learned_tounicode[gid] then
                    tbl.learned_tounicode[gid] = cps
                    newglyphs = newglyphs or {}
                    newglyphs[gid] = cps
                end
            end
        end
    end
    if not newglyphs then
        return
    end
    -- All instances of the font file share one PDF font, so all of them
    -- get the new ToUnicode entries.
    local instances = tbl.learned_shared and tbl.learned_shared.instances
    if not instances or #instances == 0 then
        instances = { { num = fontnumber, f = tbl } }
    end
    for _, inst in ipairs(instances) do
        local newchars
        for gid, cps in pairs(newglyphs) do
            local uc = inst.f.backmap[gid]
            local ch = uc and inst.f.characters[uc]
            if ch then
                local newchar = {}
                for k, v in pairs(ch) do
                    newchar[k] = v
                end
                newchar.tounicode = fontloader.utf16hex(cps)
                -- the Lua table of the instance stays in step with LuaTeX
                ch.tounicode = newchar.tounicode
                newchars = newchars or {}
                newchars[uc] = newchar
            end
        end
        if newchars then
            -- font.addcharacters only needs the characters, the type asks
            -- for a complete font
            ---@type table
            local addition = { characters = newchars }
            font.addcharacters(inst.num, addition)
        end
    end
end

-- Resolves missing glyphs with the fallback fonts. Each run of
-- consecutive missing glyphs is shaped with the first fallback, whatever
-- is still missing there with the next one, and so on. Glyphs that no
-- fallback has keep their original entry, so they are reported as
-- missing from the main font.
---@param cluster table<integer, integer> Codepoint at each byte offset of the shaped string.
---@param glyphslist table[] `{ position, glyph }` pairs of the glyphs with codepoint 0.
---@param fallback_fontdefinitions table[] Fallback fonts in declared order.
---@param direction? string Direction of the main buffer.
---@return table[] runs Replacement entries (`pos`, `remove_len`, `items`).
function M.getfallbacks(cluster, glyphslist, fallback_fontdefinitions, direction)
    -- entries: original glyph tables of consecutive characters
    local function resolve(entries, k, items)
        local tbl = fallback_fontdefinitions[k]
        if not tbl then
            for _, e in ipairs(entries) do
                items[#items + 1] = e
            end
            return
        end
        local chars = {}
        local index_at = {}
        local fbcluster = {}
        local offset = 0
        for i, e in ipairs(entries) do
            local cp = cluster[e.cluster]
            local c = unicode.utf8.char(cp)
            chars[i] = c
            index_at[offset] = i
            fbcluster[offset] = cp
            offset = offset + #c
        end
        local buf = publisher.harfbuzz.Buffer.new()
        buf:add_utf8(table.concat(chars))
        publisher.shape(tbl, buf, { direction = direction })
        local nglyphs = buf:get_glyphs()
        M.learn_tounicode(tbl, tbl.fontnum, nglyphs, fbcluster, offset)
        local is_clusterstart = {}
        for _, g in ipairs(nglyphs) do
            is_clusterstart[index_at[g.cluster]] = true
        end
        local missing = {}
        local function flush()
            if #missing > 0 then
                resolve(missing, k + 1, items)
                missing = {}
            end
        end
        local lastmissing
        for _, g in ipairs(nglyphs) do
            local i = index_at[g.cluster]
            if g.codepoint == 0 then
                -- a cluster can span more than one character
                if i ~= lastmissing then
                    repeat
                        missing[#missing + 1] = entries[i]
                        i = i + 1
                    until i > #entries or is_clusterstart[i]
                    lastmissing = index_at[g.cluster]
                end
            else
                flush()
                items[#items + 1] = {
                    pos = true,
                    fonttable = tbl,
                    fontnumber = tbl.fontnum,
                    glyph = g,
                    codepoint = g.codepoint,
                    uc = tbl.backmap[g.codepoint],
                    -- cluster in the text of the main font
                    maincluster = entries[i] and entries[i].cluster,
                }
            end
        end
        flush()
    end

    local ret = {}
    local i = 1
    while i <= #glyphslist do
        local pos = glyphslist[i][1]
        local entries = { glyphslist[i][2] }
        while i < #glyphslist and glyphslist[i + 1][1] == pos + #entries do
            i = i + 1
            entries[#entries + 1] = glyphslist[i][2]
        end
        local items = {}
        resolve(entries, 1, items)
        ret[#ret + 1] = { pos = pos, remove_len = #entries, items = items }
        i = i + 1
    end
    return ret
end

-- Builds a glyph node list from a string using HarfBuzz shaping.
-- Handles ligatures, kerning, fallback fonts, font features and the
-- color/decoration attributes encoded in `arguments`.
---@param arguments table Shaping arguments (text, font, parameters, ...).
---@return Node head Head of the resulting glyph node list.
function M.hbglyphlist(arguments)
    local tbl = arguments.tbl
    local glyphs = arguments.glyphs
    local cluster = arguments.cluster
    local parameter = arguments.parameter
    local allowbreak = arguments.allowbreak
    local newlines_at = arguments.newlines_at
    local fontfamily = parameter.fontfamily
    local direction = arguments.direction
    local fontnumber = arguments.fontnumber
    local decoration_active = parameter.textdecorationline ~= nil
    local background_active = parameter.backgroundcolor ~= nil

    local thisfont = fonts.used_fonts[fontnumber]
    local reportmissingglyphs = publisher.options.reportmissingglyphs
    local lastitemwasglyph
    local space = tbl.parameters.space
    local shrink = tbl.parameters.space_shrink
    local stretch = tbl.parameters.space_stretch
    local list, cur
    local n
    local preserve_whitespace = parameter.whitespace == "pre"
    local zeroglyphs = {}

    for i = 1, #glyphs do
        local thisglyph = glyphs[i]
        if thisglyph.codepoint == 0 then
            zeroglyphs[#zeroglyphs + 1] = { i, thisglyph }
        end
    end

    local fallbacks
    -- fallacks: remove all glyph entries that are covered by fallbacks, then
    -- re-insert a more complex table at these positions.
    -- detect the other table type in the loop below (for i=1,#glyphs do .. end)
    if #zeroglyphs > 0 and #tbl.fallback_fontdefinitions > 0 then
        fallbacks = M.getfallbacks(cluster, zeroglyphs, tbl.fallback_fontdefinitions, direction)
        for i = #fallbacks, 1, -1 do
            local fb = fallbacks[i]
            for _ = 1, fb.remove_len do
                table.remove(glyphs, fb.pos)
            end
            for j = #fb.items, 1, -1 do
                table.insert(glyphs, fb.pos, fb.items[j])
            end
        end
    end

    local thistbl

    -- Pre-compute style attributes (parameter is constant throughout the loop)
    local style_attrs = {}
    local style_attrs_len = 0
    local style_props_tmpl = nil
    local style_langcode = parameter.languagecode
    local node_set_attribute = node.set_attribute

    if parameter.bold == 1 then
        style_attrs_len = style_attrs_len + 2
        style_attrs[style_attrs_len - 1] = att_fontweight
        style_attrs[style_attrs_len] = attval_fontweight["bold"]
        style_props_tmpl = {}
        style_props_tmpl["font-weight"] = "bold"
    end
    if parameter.italic == 1 then
        style_attrs_len = style_attrs_len + 2
        style_attrs[style_attrs_len - 1] = att_fontstyle
        style_attrs[style_attrs_len] = attval_fontstyle["italic"]
    end
    if parameter.textdecorationline then
        style_attrs_len = style_attrs_len + 2
        style_attrs[style_attrs_len - 1] = att_td_line
        style_attrs[style_attrs_len] = attval_td_line[parameter.textdecorationline]
        style_attrs_len = style_attrs_len + 2
        style_attrs[style_attrs_len - 1] = att_td_style
        style_attrs[style_attrs_len] = attval_td_style[parameter.textdecorationstyle]
        style_attrs_len = style_attrs_len + 2
        style_attrs[style_attrs_len - 1] = att_td_color
        style_attrs[style_attrs_len] = publisher.current_fgcolor
    end
    if parameter.color and parameter.color ~= 1 then
        style_attrs_len = style_attrs_len + 2
        style_attrs[style_attrs_len - 1] = att_td_color
        style_attrs[style_attrs_len] = parameter.color
        style_attrs_len = style_attrs_len + 2
        style_attrs[style_attrs_len - 1] = att_color
        style_attrs[style_attrs_len] = parameter.color
    end
    -- an explicit decoration color (CSS text-decoration-color) wins over the text color
    if parameter.textdecorationline and parameter.textdecorationcolor then
        style_attrs_len = style_attrs_len + 2
        style_attrs[style_attrs_len - 1] = att_td_color
        style_attrs[style_attrs_len] = parameter.textdecorationcolor
    end
    if parameter.hyperlink then
        style_attrs_len = style_attrs_len + 2
        style_attrs[style_attrs_len - 1] = att_hyperlink
        style_attrs[style_attrs_len] = parameter.hyperlink
    end
    if parameter.backgroundcolor then
        style_attrs_len = style_attrs_len + 2
        style_attrs[style_attrs_len - 1] = att_bgcolor
        style_attrs[style_attrs_len] = parameter.backgroundcolor
        style_attrs_len = style_attrs_len + 2
        style_attrs[style_attrs_len - 1] = att_bgpadtop
        style_attrs[style_attrs_len] = tex.sp(parameter.bg_padding_top or 0)
        style_attrs_len = style_attrs_len + 2
        style_attrs[style_attrs_len - 1] = att_bgpadbot
        style_attrs[style_attrs_len] = tex.sp(parameter.bg_padding_bottom or 0)
    end
    if parameter.verticalalign then
        style_attrs_len = style_attrs_len + 2
        style_attrs[style_attrs_len - 1] = att_verticalalign
        style_attrs[style_attrs_len] = attval_verticalalign[parameter.verticalalign]
    end
    if parameter.indent then
        style_props_tmpl = style_props_tmpl or {}
        style_props_tmpl["indent"] = parameter.indent
    end
    if parameter.role then
        style_props_tmpl = style_props_tmpl or {}
        style_props_tmpl["role"] = parameter.role
        -- language of the structure element (PDF/UA), if it differs from
        -- the language of the parent element or the document
        style_props_tmpl["langtag"] = M.wordlanguage(parameter.languagecode, parameter.parentlanguagecode)
    end
    if parameter.structelemobjnum then
        style_props_tmpl = style_props_tmpl or {}
        style_props_tmpl["structelemobjnum"] = parameter.structelemobjnum
    end
    if parameter.actualtext then
        style_props_tmpl = style_props_tmpl or {}
        style_props_tmpl["actualtext"] = parameter.actualtext
    end
    if parameter.alttext then
        style_props_tmpl = style_props_tmpl or {}
        style_props_tmpl["alttext"] = parameter.alttext
    end
    if parameter.parent and parameter.parent ~= "" then
        style_props_tmpl = style_props_tmpl or {}
        style_props_tmpl["parent"] = parameter.parent
    end
    if parameter.id then
        style_props_tmpl = style_props_tmpl or {}
        style_props_tmpl["id"] = parameter.id
    end
    if parameter.rolecounter then
        style_props_tmpl = style_props_tmpl or {}
        style_props_tmpl["rolecounter"] = parameter.rolecounter
    end
    if parameter.structchain then
        style_props_tmpl = style_props_tmpl or {}
        style_props_tmpl["structchain"] = parameter.structchain
    end

    -- Pre-compute glyph creation values
    local glyph_left = parameter.left or tex.lefthyphenmin
    local glyph_right = parameter.right or tex.righthyphenmin
    local famtab = fonts.lookup_fontfamily_number_instance[fontfamily]
    local glyph_yoffset_base = 0
    if parameter.verticalalign == "sub" then
        glyph_yoffset_base = -famtab.subshift
    elseif parameter.verticalalign == "super" then
        glyph_yoffset_base = famtab.supershift
    end
    if parameter.yoffset then
        -- raised (positive) or lowered text, from CSS vertical-align
        glyph_yoffset_base = glyph_yoffset_base + parameter.yoffset
    end
    local xoffset_dir = 1
    if direction == "rtl" then
        xoffset_dir = -1
    end

    -- Pre-build allowbreak lookup set
    local allowbreak_set = {}
    for _, c in utf8.codes(allowbreak) do
        allowbreak_set[c] = true
    end

    -- Apply pre-computed styles to a node
    local function apply_styles(nd)
        for j = 1, style_attrs_len, 2 do
            node_set_attribute(nd, style_attrs[j], style_attrs[j + 1])
        end
        if style_langcode and nd.id == publisher.glyph_node then
            nd.lang = style_langcode
        end
        if style_props_tmpl then
            local p = node.getproperty(nd)
            if not p then
                p = {}
                node.setproperty(nd, p)
            end
            for k, v in next, style_props_tmpl do
                p[k] = v
            end
        end
    end

    -- PDFOptions logicaltextorder: the words of the text and their glyphs
    local wordat, words
    if publisher.page_helpers.logicaltextorder_active() then
        wordat, words = M.words_by_cluster(cluster, M.wordlanguage(style_langcode))
    end

    -- previous glyph and its cluster (byte offset), nil after fallback entries
    local prevglyph, prevcluster
    for i = 1, #glyphs do
        local thisfontnumber = fontnumber
        local thisglyph = glyphs[i]
        local cp = thisglyph.codepoint
        -- U+200B ZERO WIDTH SPACE is a default ignorable and gets removed by
        -- HarfBuzz (FLAG_REMOVE_DEFAULT_IGNORABLES), so it leaves only a gap
        -- in the cluster offsets of the surrounding glyphs. A ZWSP in that
        -- gap allows a line break.
        local glyphcluster = thisglyph.cluster
        if glyphcluster and prevcluster then
            local lo, hi = prevcluster, glyphcluster
            -- the glyph that follows the gap in logical order (rtl text
            -- has decreasing clusters)
            local nextglyph = thisglyph
            if lo > hi then
                lo, hi = hi, lo
                nextglyph = prevglyph
            end
            for bytepos = lo + 1, hi - 1 do
                local removed = cluster[bytepos]
                if removed == 8203 then
                    -- A combining mark has no advance after shaping. A break
                    -- before it would leave the mark alone at the beginning
                    -- of the line, so such a ZWSP is ignored.
                    if nextglyph.x_advance ~= 0 then
                        local p = node.new(publisher.penalty_node)
                        p.penalty = -10
                        list, cur = node.insert_after(list, cur, p)
                    end
                    break
                elseif removed == 173 then
                    -- U+00AD SOFT HYPHEN (also a default ignorable) allows a
                    -- break with a hyphen at the end of the line.
                    local hyphenchar = 45
                    if parameter.textformat and parameter.textformat.hyphenchar then
                        hyphenchar = utf8.codepoint(parameter.textformat.hyphenchar)
                    end
                    local hyphen = node.new(publisher.glyph_node)
                    hyphen.font = fontnumber
                    hyphen.char = hyphenchar
                    node_set_attribute(hyphen, att_fontfamily, fontfamily)
                    apply_styles(hyphen)
                    local disc = node.new(publisher.disc_node)
                    disc.pre = hyphen
                    apply_styles(disc)
                    list, cur = node.insert_after(list, cur, disc)
                    break
                end
            end
        end
        prevglyph, prevcluster = thisglyph, glyphcluster
        -- HarfBuzz emits a sentinel codepoint 0xFFFF with x_advance = 0 for
        -- glyphs that have been removed during complex shaping (e.g. Khmer
        -- reordering). These are invisible and have no entry in the font's
        -- characters table, so skip them to avoid producing dead glyph nodes
        -- and triggering thousands of bogus "missing glyph" warnings later.
        if cp == 65535 and (thisglyph.x_advance == 0 or thisglyph.x_advance == nil) then
            goto continue
        end
        local cpcluster = cluster[thisglyph.cluster]
        if cpcluster and cp == 0 and cpcluster > publisher.puastart then
            cp = cpcluster - publisher.puastart
        end
        local uc
        local textcluster = thisglyph.maincluster or thisglyph.cluster
        if thisglyph.pos then
            -- a special table from fallback
            thisfontnumber = thisglyph.fontnumber
            thistbl = thisglyph.fonttable
            uc = thisglyph.uc
            cp = thisglyph.codepoint
            thisglyph = thisglyph.glyph
        else
            thistbl = tbl
            uc = thistbl.backmap[cp] or cp
        end

        -- FIXME cp == 0 doesn't look right
        local tabregularspace = (
            cp == 0
            and cluster[thisglyph.cluster] == 9
            and parameter.tab ~= "hspace"
            and not parameter.tabstops
        )
        -- A font may replace the space by a glyph of its own for a language
        -- (Noto Sans CJK KR with locl for Korean), so the original
        -- character counts as well.
        if cpcluster == 32 then
            uc = 32
        end
        -- An empty glyph mapped to U+0000 would put U+0000 into the text
        -- of the PDF (see `is_null_glyph`).
        if cpcluster ~= 0 and is_null_glyph(thistbl, thisglyph) then
            goto continue
        end
        -- skip double space
        if
            i > 1
            and (uc == 32 or tabregularspace)
            and cp == glyphs[i - 1].codepoint
            and cluster[thisglyph.cluster] ~= 160
            and not preserve_whitespace
        then
            goto continue
        end
        if false then
            -- just for simple adding at the beginning
        elseif uc == 127 or (cp == 0 and cluster[thisglyph.cluster] == 127) then
            -- ignore DEL
        elseif uc == 160 and #glyphs == 1 then
            -- ignore
        elseif uc == 32 or tabregularspace then
            local thiscluster = thisglyph.cluster
            local thisclustervalue = cluster[thiscluster]
            -- A space before a danda (U+0964) or double danda (U+0965) does
            -- not break, the danda must not start a line (Hindi "है ।").
            local before_danda = thisclustervalue == 32
                and thiscluster
                and (cluster[thiscluster + 1] == 0x0964 or cluster[thiscluster + 1] == 0x0965)
            if thisclustervalue == 160 or before_danda then -- no break space
                n = node.new(publisher.penalty_node)
                n.penalty = 10000
                list, cur = node.insert_after(list, cur, n)
                n = set_glue(nil, { width = space, shrink = shrink, stretch = stretch }, "uc=32,160")
                node_set_attribute(n, publisher.att_tie_glue, 1)
                list, cur = node.insert_after(list, cur, n)
            elseif thisclustervalue == 8194 then -- en space
                n = set_glue(nil, { width = thistbl.parameters.enspace }, "uc=8194")
                -- prevent from stretching with ragged shape
                n.subtype = 1
                list, cur = node.insert_after(list, cur, n)
            elseif thisclustervalue == 8195 then -- em space
                n = set_glue(nil, { width = thistbl.parameters.emspace }, "uc=8195")
                -- prevent from stretching with ragged shape
                n.subtype = 1
                list, cur = node.insert_after(list, cur, n)
            elseif thisclustervalue == 8196 then -- three per em space
                n = set_glue(nil, { width = thistbl.parameters.thirdspace }, "uc=8196")
                -- prevent from stretching with ragged shape
                n.subtype = 1
                list, cur = node.insert_after(list, cur, n)
            elseif thisclustervalue == 8197 then -- four per em space
                n = set_glue(nil, { width = thistbl.parameters.quarterspace }, "uc=8197")
                -- prevent from stretching with ragged shape
                n.subtype = 1
                list, cur = node.insert_after(list, cur, n)
            elseif thisclustervalue == 8198 then -- six per em space
                n = set_glue(nil, { width = thistbl.parameters.sixthspace }, "uc=8198")
                -- prevent from stretching with ragged shape
                n.subtype = 1
                list, cur = node.insert_after(list, cur, n)
            elseif thisclustervalue == 8201 then -- thin space
                n = set_glue(nil, { width = thistbl.parameters.thinspace }, "uc=8201")
                -- prevent from stretching with ragged shape
                n.subtype = 1
                list, cur = node.insert_after(list, cur, n)
            elseif thisclustervalue == 8202 then -- hair space
                n = set_glue(nil, { width = thistbl.parameters.hairspace }, "uc=8202")
                -- prevent from stretching with ragged shape
                n.subtype = 1
                list, cur = node.insert_after(list, cur, n)
            elseif thisclustervalue == 8203 then
                -- U+200B ZERO WIDTH SPACE (when HarfBuzz keeps it as a space glyph)
                local p = node.new(publisher.penalty_node)
                p.penalty = -10
                list, cur = node.insert_after(list, cur, p)
            elseif thisclustervalue == 8205 then
                -- U+200D ZERO WIDTH JOINER
                -- ignore
            elseif preserve_whitespace then
                -- With spacefromfont a preserved space keeps the natural
                -- width of the interword space. The width of the digit zero
                -- is a stand-in that is only correct for monospaced fonts.
                local wswidth
                if thistbl.spacefromfont then
                    wswidth = thistbl.parameters.space
                else
                    wswidth = thistbl.zerowidth
                end
                local ws = M.add_rule(
                    nil,
                    "head",
                    { height = 0 * publisher.factor, depth = 0, width = wswidth },
                    "preserve_whitespace"
                )
                list, cur = node.insert_after(list, cur, ws)
            else
                n = set_glue(nil, { width = space, shrink = shrink, stretch = stretch }, "uc=32")
                apply_styles(n)
                node_set_attribute(n, att_spaceglue, 1)
                list, cur = node.insert_after(list, cur, n)
                if parameter.letterspacing then
                    n.width = n.width + parameter.letterspacing
                end
            end
            if decoration_active then
                node_set_attribute(n, att_td_line, attval_td_line[parameter.textdecorationline])
                node_set_attribute(n, att_td_style, attval_td_style[parameter.textdecorationstyle])
                node_set_attribute(n, att_td_color, parameter.textdecorationcolor or publisher.current_fgcolor)
            end

            if background_active then
                node_set_attribute(n, att_bgcolor, parameter.backgroundcolor)
                if parameter.bg_padding_top then
                    node_set_attribute(n, att_bgpadtop, parameter.bg_padding_top)
                end
                if parameter.bg_pading_bottom then
                    node_set_attribute(n, att_bgpadbot, parameter.bg_padding_bottom)
                end
            end
            if n then
                node_set_attribute(n, att_fontfamily, fontfamily)
            end
        elseif (cp == 0 or uc == 10) and newlines_at[thisglyph.cluster] then
            local dummypenalty
            dummypenalty = node.new(publisher.penalty_node)
            dummypenalty.penalty = 10000
            node_set_attribute(dummypenalty, att_newline, 1)
            list, cur = node.insert_after(list, cur, dummypenalty)

            local ht = famtab.size
            local strut = M.add_rule(nil, "head", { height = ht * 0.75, depth = 0.25 * ht, width = 0 }, "newline")
            node_set_attribute(strut, att_newline, 1)
            publisher.attribute_helpers.setprop(strut, "origin", "strut newline hb")
            list, cur = node.insert_after(list, cur, strut)

            local p1, g, p2
            p1 = node.new(publisher.penalty_node)
            p1.penalty = 10000

            g = set_glue(nil, { stretch = 2 ^ 16, stretch_order = 2 })

            p2 = node.new(publisher.penalty_node)
            p2.penalty = -10000
            node_set_attribute(p1, att_newline, 1)
            node_set_attribute(p2, att_newline, 1)
            node_set_attribute(g, att_newline, 1)

            -- important for empty lines (adjustlineheight)
            node_set_attribute(p1, att_fontfamily, fontfamily)

            list, cur = node.insert_after(list, cur, p1)
            list, cur = node.insert_after(list, cur, g)
            list, cur = node.insert_after(list, cur, p2)

            -- add glue so next word can hyphenate (#274)
            g = set_glue(nil, {})
            list, cur = node.insert_after(list, cur, g)
        elseif cp == 0 then
            local code = cluster[thisglyph.cluster]
            if code == 9 then
                if parameter.tabstops then
                    -- the tab stops set its width, this is the width it
                    -- keeps once the stops run out
                    local tabglue = set_glue(nil, { width = space })
                    node_set_attribute(tabglue, publisher.att_tab, 1)
                    node_set_attribute(tabglue, att_fontfamily, fontfamily)
                    list, cur = node.insert_after(list, cur, tabglue)
                elseif parameter.tab == "hspace" then
                    local tabglue = set_glue(nil, { width = 0, stretch = 2 ^ 16, stretch_order = 3 })
                    publisher.attribute_helpers.setprop(tabglue, "textseparator", true)
                    list, cur = node.insert_after(list, cur, tabglue)
                else
                    -- a regular space, handled above (tabregularspace)
                end
            elseif code == 131 then
                -- U+0083 NO BREAK HERE (also U+2060 WORD JOINER, mapped to
                -- U+0083 in mknodes): forbid a line break at this position (#695).
                local pen = node.new(publisher.penalty_node)
                pen.penalty = 10000
                list, cur = node.insert_after(list, cur, pen)
            else
                if reportmissingglyphs then
                    local lvl = reportmissingglyphs == "warning" and "warn" or "error"
                    fonts.report_missing_glyph(lvl, thisfont.name, code, "loc", "hbglyphlist")
                end
            end
        else
            n = node.new(publisher.glyph_node, 1)
            n.font = thisfontnumber
            n.char = uc
            n.uchyph = 1
            n.left = glyph_left
            n.right = glyph_right
            if glyph_yoffset_base ~= 0 then
                n.yoffset = glyph_yoffset_base
            end

            if thisglyph.x_offset ~= 0 then
                n.xoffset = xoffset_dir * thisglyph.x_offset * thistbl.mag
            end
            if thisglyph.y_offset ~= 0 then
                n.yoffset = glyph_yoffset_base + thisglyph.y_offset * thistbl.mag
            end
            node_set_attribute(n, att_fontfamily, fontfamily)
            apply_styles(n)
            list, cur = node.insert_after(list, cur, n)
            local word = wordat and wordat[textcluster]
            if word then
                word.n = word.n + 1
                for _, c in ipairs(glyph_codepoints(thistbl, cp) or {}) do
                    word.glyphtext[#word.glyphtext + 1] = c
                end
                publisher.attribute_helpers.setprop(n, "logword", word)
                local idx = word.index_at[textcluster]
                if idx then
                    word.starts[idx] = true
                    publisher.attribute_helpers.setprop(n, "logindex", idx)
                end
            end

            if cur and cur.prev and cur.prev.id == publisher.glyph_node then
                lastitemwasglyph = true
            end

            -- glyph ids inserted by sd:symbol()
            local thischar = thistbl.characters[uc]
            if uc > publisher.puastart and thisglyph.codepoint == 0 and thischar then
                thisglyph.x_advance = thischar.hadvance
            end

            -- thischar can be nil for glyphs produced by complex shaping (e.g. Khmer
            -- subscript consonant stacks) whose backmapped codepoint has no entry in
            -- the font's characters table. In that case there is no font-defined
            -- advance to compare against, so skip the kerning correction.
            local diff = thischar and (thisglyph.x_advance - thischar.hadvance) or 0
            local kernvalue = diff * tbl.mag
            if parameter.letterspacing then
                kernvalue = kernvalue + parameter.letterspacing
            end
            if kernvalue ~= 0 then
                local property = "kernafter"
                if direction == "rtl" then
                    property = "kernbefore"
                end
                publisher.attribute_helpers.setprop(cur, property, kernvalue)
            end
            if uc == -1 then
            elseif uc > publisher.puastart then
                -- ignore
            elseif (uc == 45 or uc == 8211) and lastitemwasglyph and allowbreak_set[45] then
                -- only break if allowbreak contains the hyphen char
                local pen = node.new(publisher.penalty_node)
                pen.penalty = 10000
                list = node.insert_before(list, cur, pen)
                local disc = node.new(publisher.disc_node)
                list, cur = node.insert_after(list, cur, disc)
                local g = set_glue(nil)
                apply_styles(pen)
                apply_styles(disc)
                apply_styles(g)
                list, cur = node.insert_after(list, cur, g)
            elseif allowbreak_set[uc] then
                -- allowbreak lists characters where the publisher may break lines
                local pen = node.new(publisher.penalty_node)
                pen.penalty = 0
                list, cur = node.insert_after(list, cur, pen)
            end
        end
        ::continue::
    end

    if words then
        M.check_words(words)
    end
    if not list then
        -- All glyphs were skipped (missing from the font and already
        -- reported, DEL, a lone no-break space, removed during shaping).
        return node.new("hlist")
    end
    local aa = parameter.add_attributes or {}
    for i = 1, #aa do
        publisher.attribute_helpers.set_attribute_recurse(list, aa[i][1], aa[i][2])
    end
    return list
end

-- Builds a deterministic instance key for `parameter` so font instances can
-- be cached and reused.
---@param parameter table Font parameters (family, style, weight, ...).
---@return string key
function M.getinstancename(parameter)
    local instancename
    if parameter.bold == 1 then
        if parameter.italic == 1 then
            instancename = "bolditalic"
        else
            instancename = "bold"
        end
    elseif parameter.italic == 1 then
        instancename = "italic"
    else
        instancename = "normal"
    end
    if parameter.fontsize == "small" then
        instancename = instancename .. "script"
    end
    return instancename
end

-- The script for HarfBuzz that the language fixes: CJK languages keep
-- one script for the whole text, otherwise HarfBuzz takes it from the
-- first character (Latin in "XML数据"). The OpenType language tag
-- selects the regional glyph forms.
---@param locale string Internal locale such as `zh_tw` or `de`.
---@return string? script ISO 15924 tag.
local function language_script(locale)
    local langcode, region = string.match(locale, "^(%a+)_?(%a*)")
    if langcode == "zh" then
        if region == "tw" or region == "hk" or region == "mo" or region == "hant" then
            return "Hant"
        end
        return "Hans"
    elseif langcode == "ja" then
        return "Hani"
    end
    return nil
end

-- Script of each code point, false for Common, Inherited and Unknown.
---@type table<integer, string|false>
local script_cache = {}

-- Scripts that are set together (Japanese, Chinese with Bopomofo).
local script_group = { Hani = "Hani", Hira = "Hani", Kana = "Hani", Bopo = "Hani" }

---@param cp integer
---@return string|false
local function script_of(cp)
    local sc = script_cache[cp]
    if sc == nil then
        sc = tostring(publisher.harfbuzz.unicode.script(cp))
        if sc == "Zyyy" or sc == "Zinh" or sc == "Zzzz" then
            sc = false
        end
        script_cache[cp] = sc
    end
    return sc
end

-- Splits a string into runs of one script (Unicode script itemization,
-- UAX #24): HarfBuzz shapes a buffer with one script, which it guesses
-- from the first letter, so Bengali after a Latin letter would be shaped
-- as Latin. Common characters (spaces, digits, punctuation) and
-- combining marks belong to the run before them, at the start to the
-- first run.
---@param str string
---@return {[1]: string, [2]: string}[]? runs Text and script of each run, nil if there is only one.
function M.split_by_script(str)
    if not string.find(str, "[\128-\255]") then
        return nil
    end
    local runs = {}
    local runstart, curscript, curgroup
    local pos = 0
    for c in unicode.utf8.gmatch(str, ".") do
        local sc = script_of(unicode.utf8.byte(c))
        if sc then
            local grp = script_group[sc] or sc
            if not curscript then
                runstart, curscript, curgroup = 0, sc, grp
            elseif grp ~= curgroup then
                runs[#runs + 1] = { string.sub(str, runstart + 1, pos), curscript }
                runstart, curscript, curgroup = pos, sc, grp
            end
        end
        pos = pos + #c
    end
    if #runs == 0 then
        return nil
    end
    runs[#runs + 1] = { string.sub(str, runstart + 1), curscript }
    return runs
end

-- Horizontal direction of each script, as HarfBuzz derives it.
---@type table<string, string>
local script_direction_cache = {}

---@param script string ISO 15924 tag.
---@return string direction `"ltr"` or `"rtl"`.
local function script_direction(script)
    local dir = script_direction_cache[script]
    if not dir then
        local buf = publisher.harfbuzz.Buffer.new()
        buf:set_script(publisher.harfbuzz.Script.new(script))
        buf:guess_segment_properties()
        dir = tostring(buf:get_direction())
        script_direction_cache[script] = dir
    end
    return dir
end

-- Top-level entry point: turns a string `str` plus `parameter` (font,
-- color, decoration, ...) into a node list shaped with HarfBuzz.
---@param str string Text segment.
---@param parameter? table Style/font parameters.
---@param _origin? string Origin tag (debugging).
---@param bidi_offset? integer Byte position of `str` in the paragraph text (`parameter.bidi_par`).
---@return Node head Head of the glyph node list.
---@return string? maindirection Paragraph direction (`"ltr"`/`"rtl"`) when known.
function M.mknodes(str, parameter, _origin, bidi_offset)
    parameter = parameter or {}
    -- if it's an empty string, we make a zero-width rule
    if not str or string.len(str) == 0 then
        -- a space char can have a width, so we return a zero width something
        local strut = M.add_rule(nil, "head", { height = 1 * publisher.factor, depth = 0, width = 0 }, "pardir")
        publisher.attribute_helpers.setprop(strut, "pardir", parameter.direction)
        return strut, parameter.direction
    end
    local languagecode = parameter.languagecode or publisher.defaultlanguage

    local fontfamily = parameter.fontfamily
    if parameter.monospace then
        fontfamily = fonts.lookup_fontfamily_name_number.monospace
    end
    local fontnumber = fonts.get_fontinstance(fontfamily, M.getinstancename(parameter))
    local tbl = fonts.used_fonts[fontnumber]

    -- Convert letterspacing_em (in 1/1000 em) to absolute letterspacing based on font size
    if parameter.letterspacing_em and not parameter.letterspacing then
        local fam_instance = fonts.lookup_fontfamily_number_instance[fontfamily]
        if fam_instance and fam_instance.size then
            parameter.letterspacing = parameter.letterspacing_em * fam_instance.size / 1000
        end
    end

    ---@type string?
    local maindirection
    ---@type [integer?, string, integer?, string?][] direction, text, embedding level, script
    local segments
    if parameter.bidi and str ~= "\n" then
        local dir = 0
        if parameter.direction == "ltr" then
            dir = 1
        elseif parameter.direction == "rtl" then
            dir = 2
        end
        if parameter.bidi_par and bidi_offset then
            segments = M.bidi_slice(parameter.bidi_par, bidi_offset, bidi_offset + #str - 1)
        else
            segments = assert(splib.segmentize_text(str, dir))
        end
        if segments[1][1] == 0 then
            maindirection = "ltr"
        else
            maindirection = "rtl"
        end
    else
        -- bidi disabled: let HarfBuzz auto-detect the segment direction from
        -- the script, so Latin text isn't reversed when the paragraph is rtl.
        -- The paragraph-level maindirection still drives line layout.
        local dir = nil
        segments = {}
        if parameter.direction == "rtl" then
            -- A bare newline (from <Br/>) is script-neutral, so HarfBuzz would
            -- auto-detect it as ltr and wrap it in an opposite-direction
            -- segment, nudging the following centered line off-center. Keep it
            -- aligned to the rtl paragraph direction instead.
            if str == "\n" then
                dir = 1
            end
            maindirection = "rtl"
        elseif parameter.direction == "ltr" then
            maindirection = "ltr"
        end
        segments[1] = { dir, str }
    end
    maindirection = parameter.direction or maindirection
    local nodelistsegments

    -- With bidi, every run carries its embedding level (UAX #9). A run with
    -- a higher level is nested in dir nodes inside the lower ones, so that
    -- digits in right-to-left text stay with that text in a left-to-right
    -- paragraph. curlevel is the level of the innermost open dir node.
    local paralevel = maindirection == "rtl" and 1 or 0
    local curlevel = paralevel
    ---@param lvl integer
    ---@param sign "+"|"-"
    ---@param ref Node node to take the properties and the font family from
    ---@return Node
    local function new_dirnode(lvl, sign, ref)
        local dirnode = node.new(publisher.dir_node)
        dirnode.dir = sign .. (lvl % 2 == 0 and "TLT" or "TRT")
        node.setproperty(dirnode, node.getproperty(ref))
        local ff = publisher.attribute_helpers.get_attribute(ref, "fontfamily")
        publisher.attribute_helpers.set_attribute(dirnode, "fontfamily", ff)
        return dirnode
    end

    local locale = "en"
    if languagecode and publisher.languages_id_lang[languagecode].locale then
        locale = publisher.languages_id_lang[languagecode].locale
    end
    -- HarfBuzz needs a BCP 47 tag: the internal locale `sc` would be
    -- Sardinian instead of Serbian (Cyrillic). `nil` for "Other" (`--`).
    ---@type string?
    local thislang = publisher.language.bcp47(locale)
    local langscript = thislang and language_script(locale)
    if not langscript then
        -- each run of one script is shaped on its own
        local itemized = {}
        for _, seg in ipairs(segments) do
            local runs = M.split_by_script(seg[2])
            local level = seg[3]
            if runs and not seg[1] and not level then
                -- Without bidi, HarfBuzz used to take the direction of the
                -- whole segment from its first script. The runs stay
                -- together if they all have this direction: they get one
                -- embedding level, so they end up in one dir node like the
                -- segment before. Mixed directions (Latin in Arabic) are
                -- shaped as one segment, as without the split.
                local dir = script_direction(runs[1][2])
                for j = 2, #runs do
                    if script_direction(runs[j][2]) ~= dir then
                        runs = nil
                        break
                    end
                end
                if runs then
                    if dir == "rtl" then
                        level = 1
                    else
                        level = paralevel == 1 and 2 or 0
                    end
                end
            end
            if runs then
                for _, run in ipairs(runs) do
                    itemized[#itemized + 1] = { seg[1], run[1], level, run[2] }
                end
            else
                itemized[#itemized + 1] = seg
            end
        end
        segments = itemized
    end

    for i = 1, #segments do
        str = segments[i][2]
        ---@type 0|1|string|nil 0/"ltr" or 1/"rtl"; later the shape() result.
        local direction = segments[i][1]
        local thissegment
        ---@type string?
        local script = langscript or segments[i][4]

        -- U+2060 WORD JOINER is a default ignorable and gets removed by
        -- HarfBuzz (FLAG_REMOVE_DEFAULT_IGNORABLES) before it reaches the
        -- glyph list. Map it to U+0083 (NO BREAK HERE), which survives
        -- shaping as a .notdef glyph and is turned into a no-break
        -- penalty in hbglyphlist (#695).
        str = string.gsub(str, "\226\129\160", "\194\131")

        local newlines_at = {}

        local cluster = {}
        local pos = 0
        for c in unicode.utf8.gmatch(str, ".") do
            cluster[pos] = unicode.utf8.byte(c)
            if c == "\n" then
                newlines_at[pos] = true
            end
            pos = pos + #c
        end
        local buf = publisher.harfbuzz.Buffer.new()
        buf:add_utf8(str)
        if direction == 0 then
            direction = "ltr"
        elseif direction == 1 then
            direction = "rtl"
        end
        -- the numeric bidi directions are converted to strings above
        ---@cast direction string?
        -- shape returns the guessed script and direction from the buffer
        script, direction = publisher.shape(tbl, buf, { language = thislang, script = script, direction = direction })
        local glyphs = buf:get_glyphs()
        if #glyphs == 0 then
            goto nextsegment
        end
        M.learn_tounicode(tbl, fontnumber, glyphs, cluster, pos)
        thissegment = M.hbglyphlist({
            glyphs = glyphs,
            tbl = tbl,
            cluster = cluster,
            parameter = parameter,
            allowbreak = parameter.allowbreak or " -",
            newlines_at = newlines_at,
            script = script,
            direction = direction or maindirection,
            fontnumber = fontnumber,
        })
        direction = direction or 0
        if segments[i][3] then
            local level = segments[i][3]
            if nodelistsegments then
                local tail = node.tail(nodelistsegments)
                while curlevel > level do
                    nodelistsegments, tail = node.insert_after(nodelistsegments, tail, new_dirnode(curlevel, "-", tail))
                    curlevel = curlevel - 1
                end
            end
            local open = {}
            while curlevel < level do
                curlevel = curlevel + 1
                open[#open + 1] = new_dirnode(curlevel, "+", thissegment)
            end
            for j = #open, 1, -1 do
                thissegment = node.insert_before(thissegment, thissegment, open[j])
            end
        else
            thissegment = M.setsegmentdir(thissegment, direction, maindirection)
        end

        if nodelistsegments then
            local tail = node.tail(nodelistsegments)
            tail.next = thissegment
            thissegment.prev = tail
        else
            nodelistsegments = thissegment
        end
        ::nextsegment::
    end
    if nodelistsegments then
        local tail = node.tail(nodelistsegments)
        while curlevel > paralevel do
            nodelistsegments, tail = node.insert_after(nodelistsegments, tail, new_dirnode(curlevel, "-", tail))
            curlevel = curlevel - 1
        end
    end
    if maindirection then
        publisher.attribute_helpers.setprop(nodelistsegments, "pardir", maindirection)
    end
    if not nodelistsegments then
        local strut = M.add_rule(nil, "head", { height = 1 * publisher.factor, depth = 0, width = 0 }, "pardir")
        return strut, parameter.direction
    end
    return nodelistsegments, maindirection
end

-- Runs the bidi algorithm on the text of a whole paragraph. The result is
-- used by mknodes for every text part of the paragraph, so that the
-- neutral characters at the borders of the parts get the right level and
-- runs that span several parts end up in one group.
---@param text string Text of the whole paragraph.
---@param direction? string Paragraph direction ("ltr", "rtl" or nil).
---@return table? bidi_par { text, runs = { {start, stop, dir, level}, ... } }
function M.bidi_paragraph(text, direction)
    if text == "" then
        return nil
    end
    local dir = 0
    if direction == "ltr" then
        dir = 1
    elseif direction == "rtl" then
        dir = 2
    end
    local paralevel = direction == "rtl" and 1 or 0
    local runs = {}
    local pos = 1
    -- A newline (<Br/>) is a paragraph separator for the bidi algorithm, and
    -- the Go implementation only handles one paragraph. So every line is
    -- analyzed on its own, with the same base direction.
    while pos <= #text do
        local nl = string.find(text, "\n", pos, true)
        local stop = nl and nl - 1 or #text
        if stop >= pos then
            local ok, segments = pcall(splib.segmentize_text, string.sub(text, pos, stop), dir)
            if not ok or type(segments) ~= "table" or not segments[1] then
                return nil
            end
            for i = 1, #segments do
                local seg = segments[i]
                local len = #seg[2]
                runs[#runs + 1] = { start = pos, stop = pos + len - 1, dir = seg[1], level = seg[3] }
                pos = pos + len
            end
            if pos ~= stop + 1 then
                return nil
            end
        end
        if nl then
            runs[#runs + 1] = { start = nl, stop = nl, dir = paralevel, level = paralevel }
            pos = nl + 1
        end
    end
    return { text = text, runs = runs }
end

-- Returns the bidi segments ({ dir, text, level }) of the part of the
-- paragraph text from byte `first` to byte `last`.
---@param bidi_par table Result of bidi_paragraph.
---@param first integer
---@param last integer
---@return table segments
function M.bidi_slice(bidi_par, first, last)
    local segments = {}
    local runs = bidi_par.runs
    for i = 1, #runs do
        local run = runs[i]
        if run.stop >= first and run.start <= last then
            local a = math.max(run.start, first)
            local b = math.min(run.stop, last)
            segments[#segments + 1] = { run.dir, string.sub(bidi_par.text, a, b), run.level }
        end
    end
    return segments
end

-- Joins neighboring dir groups of the same direction: a dir node that closes
-- a group, followed by one that opens a group of the same direction, is
-- removed together with it. mknodes closes all groups at the end of every
-- text part, this restores runs that span several parts.
---@param head Node Paragraph node list.
---@return Node head
function M.join_dir_groups(head)
    local dir_id = publisher.dir_node
    local whatsit_id = publisher.whatsit_node
    local rule_id = publisher.rule_node
    local changed = true
    while changed do
        changed = false
        ---@type Node?
        local cur = head
        while cur do
            local nxt = cur.next
            if cur.id == dir_id and string.sub(cur.dir, 1, 1) == "-" then
                local other = nxt
                while other and (other.id == whatsit_id or (other.id == rule_id and other.width == 0)) do
                    other = other.next
                end
                if other and other.id == dir_id and other.dir == "+" .. string.sub(cur.dir, 2) then
                    nxt = other.next
                    -- neither is the head: a closing dir node always
                    -- follows its opening one
                    node.remove(head, cur)
                    node.free(cur)
                    node.remove(head, other)
                    node.free(other)
                    changed = true
                end
            end
            cur = nxt
        end
    end
    return head
end

-- Returns true if `str` probably contains right-to-left characters (Hebrew,
-- Arabic, Syriac, Thaana, NKo and their presentation forms). A cheap byte
-- test; false positives (Armenian, Latin ligatures) only cost a bidi run.
---@param str string
---@return boolean
function M.has_rtl(str)
    return string.find(str, "[\214-\223]") ~= nil -- U+0580 to U+07FF
        or string.find(str, "\224[\160-\163]") ~= nil -- U+0800 to U+08FF
        or string.find(str, "\239[\172-\187]") ~= nil -- U+FB00 to U+FEFF
        or string.find(str, "\240[\144\158]") ~= nil -- U+10000 to U+10FFF, U+1E000 to U+1EFFF
end

-- Code point ranges that are not strong characters although they are in a
-- right-to-left block: Hebrew points, Arabic marks, digits and separators.
local rtl_weak_ranges = {
    { 0x0591, 0x05C7 },
    { 0x0600, 0x0605 },
    { 0x060C, 0x060C },
    { 0x0610, 0x061A },
    { 0x064B, 0x066C },
    { 0x0670, 0x0670 },
    { 0x06D6, 0x06ED },
    { 0x06F0, 0x06F9 },
}

---@param cp integer
---@return "ltr"|"rtl"|nil
local function strong_direction(cp)
    if cp < 0x41 then
        return nil
    end
    if cp <= 0x5A or (cp >= 0x61 and cp <= 0x7A) then
        return "ltr"
    end
    if
        (cp >= 0x0590 and cp <= 0x08FF)
        or (cp >= 0xFB1D and cp <= 0xFDFF)
        or (cp >= 0xFE70 and cp <= 0xFEFE)
        or (cp >= 0x10800 and cp <= 0x10FFF)
        or (cp >= 0x1E800 and cp <= 0x1EFFF)
    then
        for i = 1, #rtl_weak_ranges do
            local r = rtl_weak_ranges[i]
            if cp >= r[1] and cp <= r[2] then
                return nil
            end
        end
        return "rtl"
    end
    -- letters of other scripts; skip punctuation, symbols and marks
    if
        cp >= 0xC0
        and cp ~= 0xD7
        and cp ~= 0xF7
        and not (cp >= 0x0300 and cp <= 0x036F)
        and not (cp >= 0x2000 and cp <= 0x2BFF)
        and not (cp >= 0x3000 and cp <= 0x303F)
        and not (cp >= 0xFE00 and cp <= 0xFE6F)
        and not (cp >= 0xFF00 and cp <= 0xFF20)
    then
        return "ltr"
    end
    return nil
end

-- Returns the paragraph direction of `str` from its first strong character
-- (UAX #9, rule P2), or nil if there is none.
---@param str string
---@return "ltr"|"rtl"|nil
function M.first_strong_direction(str)
    for _, cp in utf8.codes(str) do
        local dir = strong_direction(cp)
        if dir then
            return dir
        end
    end
    return nil
end

-- Wraps `nodelist` in `dir` whatsits so it is treated as a bidi segment
-- with the given direction inside the surrounding `maindirection`.
---@param nodelist Node
---@param direction integer|string Segment direction (0/`"ltr"` or 1/`"rtl"`).
---@param maindirection? string Surrounding paragraph direction (`"ltr"`/`"rtl"`).
---@return Node head
function M.setsegmentdir(nodelist, direction, maindirection)
    local dirstring
    if direction == 0 or direction == "ltr" then
        dirstring = "TLT"
    elseif direction == 1 or direction == "rtl" then
        dirstring = "TRT"
    end

    -- don't do anything if this segment goes in the paragraph direction
    if (maindirection == nil or maindirection == "ltr") and dirstring == "TLT" then
        return nodelist
    elseif maindirection == "rtl" and dirstring == "TRT" then
        return nodelist
    end

    local dirstart = node.new(publisher.dir_node)
    local dirend = node.new(publisher.dir_node)
    dirstart.dir = "+" .. dirstring
    dirend.dir = "-" .. dirstring
    node.setproperty(dirstart, node.getproperty(nodelist))
    local ff = publisher.attribute_helpers.get_attribute(nodelist, "fontfamily")
    publisher.attribute_helpers.set_attribute(dirstart, "fontfamily", ff)
    nodelist = node.insert_before(nodelist, nodelist, dirstart)

    local tail = node.tail(nodelist)
    local tailff = publisher.attribute_helpers.get_attribute(tail, "fontfamily")
    publisher.attribute_helpers.set_attribute(dirend, "fontfamily", tailff)
    node.setproperty(dirend, node.getproperty(tail))
    node.insert_after(nodelist, tail, dirend)
    return nodelist
end

-- Inserts an hrule at the head or tail of `nodelist`. With a `nil`
-- nodelist the bare rule node is returned.
---@param nodelist Node?
---@param head_or_tail "head"|"tail"
---@param parameter table Rule parameters (`width`, `height`, `depth`, `color`, ...).
---@param origin? string Origin tag (debugging).
---@return Node nodelist
---@return Node? rule The rule node (only in the "tail" case).
function M.add_rule(nodelist, head_or_tail, parameter, origin)
    parameter = parameter or {}

    local n = node.new(publisher.rule_node)
    n.width = parameter.width
    n.height = parameter.height
    n.depth = parameter.depth
    if origin then
        publisher.attribute_helpers.setprop(n, "origin", origin)
    end
    if not nodelist then
        return n
    end

    if head_or_tail == "head" then
        nodelist = node.insert_before(nodelist, nodelist, n)
        return nodelist
    else
        local last = node.slide(nodelist)
        last.next = n
        n.prev = last
        return nodelist, n
    end
    ---@diagnostic disable-next-line: unreachable-code
    assert(false, "never reached") -- luacheck: ignore 511
end

-- Returns an hbox containing a custom label string, sized to `labelwidth`
-- and aligned according to `labelalign`.
---@param label Node Label contents as a node list.
---@param labelwidth integer Target width in sp.
---@param options table Style options.
---@param labelsep_wd integer Separator width in sp.
---@param labelalign "left"|"center"|"right"
---@return Node hbox
function M.whatever_hbox(label, labelwidth, options, labelsep_wd, labelalign)
    local fam = options.fontfamily
    labelsep_wd = labelsep_wd or fonts.lookup_fontfamily_number_instance[fam].size / 2
    labelalign = labelalign or "right"
    local shrink_glue = set_glue(nil, { shrink = 2 ^ 16, shrink_order = 3, width = labelwidth })
    local label_sep = set_glue(nil, { width = labelsep_wd })

    local label_hbox
    if labelalign == "right" then
        shrink_glue.next = label
        local t = node.slide(label)
        t.next = label_sep
        label_hbox = node.hpack(shrink_glue, labelwidth, "exactly")
    else
        local t = node.slide(label)
        t.next = label_sep
        label_sep.next = shrink_glue
        label_hbox = node.hpack(label, labelwidth, "exactly")
    end
    publisher.attribute_helpers.set_attribute(label_hbox.head, "fontfamily", fam)
    label_hbox.head = M.addstrut(label_hbox.head, "head", "whatever_hbox/strut")

    return label_hbox
end

-- Returns the natural width of a glue node, falling back to the spec when
-- the node has no inline width.
---@param n Node Glue node.
---@return integer width Width in sp.
function M.get_glue_size(n)
    local spec

    if node.has_field(n, "spec") then
        spec = assert(n.spec)
    else
        spec = n
    end
    return spec.width
end

-- White space between words (no word of its own).
local wordseparators = {
    [9] = true,
    [10] = true,
    [13] = true,
    [32] = true,
    [160] = true,
    [0x1680] = true,
    [0x2000] = true,
    [0x2001] = true,
    [0x2002] = true,
    [0x2003] = true,
    [0x2004] = true,
    [0x2005] = true,
    [0x2006] = true,
    [0x2007] = true,
    [0x2008] = true,
    [0x2009] = true,
    [0x200A] = true,
    [0x202F] = true,
    [0x205F] = true,
    [0x3000] = true,
}

-- The words of a shaped string, for PDFOptions logicaltextorder. Each word
-- records its text in reading order (`text`), the text its glyphs give in
-- the order of the nodes (`glyphtext`) and the number of glyphs (`n`).
-- `index_at` gives the index in `text` of each byte offset, `starts` the
-- indexes where the cluster of a glyph starts (for the parts of a word
-- broken across lines).
---@param cluster table<integer, integer> Code point at each byte offset.
---@param lang? string BCP 47 tag if the text has another language than the document.
---@return table<integer, table> wordat Word at each byte offset.
---@return table[] words
function M.words_by_cluster(cluster, lang)
    local offsets = {}
    for pos in pairs(cluster) do
        offsets[#offsets + 1] = pos
    end
    table.sort(offsets)
    local wordat, words = {}, {}
    local word
    for _, pos in ipairs(offsets) do
        local cp = cluster[pos]
        -- A soft hyphen (U+00AD) has no glyph and is not part of the text
        -- of the word. At a line break the hyphen glyph gets it as
        -- ActualText (`insert_actualtext`).
        if wordseparators[cp] then
            word = nil
        elseif cp ~= 0xAD then
            if not word then
                word = { text = {}, glyphtext = {}, n = 0, lang = lang, index_at = {}, starts = {} }
                words[#words + 1] = word
            end
            word.text[#word.text + 1] = cp
            word.index_at[pos] = #word.text
            wordat[pos] = word
        end
    end
    return wordat, words
end

-- BCP 47 tag of a language, nil if it is unknown.
---@param languagecode? integer
---@return string?
function M.langtag(languagecode)
    local l = languagecode and publisher.languages_id_lang[languagecode]
    return l and l.locale and publisher.language.bcp47(l.locale)
end

-- BCP 47 tag of a language, nil if it is unknown or the same as the
-- inherited language: the language of the parent element, if given,
-- otherwise the language of the document (the catalog /Lang).
---@param languagecode? integer
---@param parentcode? integer
---@return string?
function M.wordlanguage(languagecode, parentcode)
    local tag = M.langtag
    local t = tag(languagecode)
    if t and t ~= tag(parentcode or publisher.defaultlanguage) then
        return t
    end
    return nil
end

-- Marks the words that need their text as ActualText: words whose glyphs
-- give another text than the input, because of reordered glyphs (Indic
-- vowel signs before the consonant), ligatures without a code point of
-- their own (Arabic lam-alef) or glyphs without a code point. Right-to-
-- left text needs no ActualText of its own: LuaTeX writes its glyphs in
-- node (reading) order, only the positions run from right to left, and
-- programs that read the structure (Acrobat, screen readers) take the
-- text in that order.
---@param words table[] From `words_by_cluster`, after the glyphs are made.
function M.check_words(words)
    for _, word in ipairs(words) do
        local needed = false
        if word.n > 0 then
            local a, b = word.text, word.glyphtext
            if #a ~= #b then
                needed = true
            else
                for i = 1, #a do
                    if a[i] ~= b[i] then
                        needed = true
                        break
                    end
                end
            end
        end
        word.actualtext = needed or nil
        word.glyphtext = nil
        word.index_at = nil
    end
end

-- The text of the glyphs `first` to `last` of `word` (all glyphs of the
-- word in one list, for example the part on one line of a word broken
-- across lines): from the first character of their clusters to the
-- character before the next cluster of the word. A cluster can have
-- glyphs in two parts, for example a vowel sign drawn before its
-- consonant (Myanmar U+1031, Tamil U+0BC8) with something between the
-- two glyphs that ends the marked content. Its text goes to the first
-- of these parts only, so every character of the word appears once in
-- the extracted text. The text is empty if the parts before took all.
---@param word table From `words_by_cluster`.
---@param first Node
---@param last Node
---@return integer[]? codepoints nil if the glyphs have no cluster index.
local function wordpart_text(word, first, last)
    local lo, hi
    local m = first
    while m do
        if m.id == publisher.glyph_node then
            local mp = node.getproperty(m)
            local idx = mp and mp.logword == word and mp.logindex
            if idx then
                lo = (lo == nil or idx < lo) and idx or lo
                hi = (hi == nil or idx > hi) and idx or hi
            end
        end
        if m == last then
            break
        end
        m = m.next
    end
    if not lo then
        return nil
    end
    local stop = #word.text
    for idx in pairs(word.starts) do
        if idx > hi and idx - 1 < stop then
            stop = idx - 1
        end
    end
    local taken = word.taken
    if not taken then
        taken = {}
        word.taken = taken
    end
    local text = {}
    for i = lo, stop do
        if not taken[i] then
            taken[i] = true
            text[#text + 1] = word.text[i]
        end
    end
    return text
end

local pdf_literal_subtype = node.subtype("pdf_literal")

-- Literal mode for the marked content of an ActualText that starts at
-- `first`. LuaTeX has no literal mode that begins a text object (BT),
-- mode 4 (text) even ends it (`pdf_literal` in pdfliteral.c). Mode 2
-- (always) keeps it open, so BDC and EMC stay inside the text object.
-- That is only right if a text object is open before `first`: a glyph
-- comes before it in the list, with nothing in between that ends the
-- text object. Otherwise BDC would come before BT and EMC after it, so
-- the literals end the text object (mode 1, page).
---@param first Node
---@return integer mode
local function actualtext_mode(first)
    local p = first.prev
    while p do
        local id = p.id
        if id == publisher.glyph_node then
            return 2
        elseif id == publisher.whatsit_node then
            if not (p.subtype == pdf_literal_subtype and p.mode == 2) then
                return 1
            end
        elseif
            id ~= publisher.glue_node
            and id ~= publisher.kern_node
            and id ~= publisher.penalty_node
            and id ~= publisher.disc_node
        then
            return 1
        end
        p = p.prev
    end
    return 1
end

-- Wraps the nodes `first` to `last` in a marked content sequence with
-- `codepoints` as ActualText.
---@param head Node
---@param first Node
---@param last Node
---@param codepoints integer[]
---@param lang? string BCP 47 tag.
---@param mode integer Literal mode (2: inside the open text object, 1: page).
---@return Node head
---@return Node emc
local function wrap_actualtext(head, first, last, codepoints, lang, mode)
    local bdc = node.new("whatsit", "pdf_literal")
    bdc.data = "/Span <<"
        .. (lang and string.format("/Lang (%s) ", lang) or "")
        .. "/ActualText "
        .. publisher.utf8_to_utf16_string_pdf(utf8.char(table.unpack(codepoints)))
        .. ">> BDC"
    local emc = node.new("whatsit", "pdf_literal")
    emc.data = "EMC"
    bdc.mode = mode
    emc.mode = mode
    local props = node.getproperty(first)
    for _, lit in ipairs({ bdc, emc }) do
        lit.attr = first.attr
        local lp = {}
        if type(props) == "table" then
            for k, v in pairs(props) do
                lp[k] = v
            end
        end
        lp.logword = nil
        lp.logindex = nil
        lp.softhyphen = nil
        node.setproperty(lit, lp)
    end
    head = node.insert_before(head, first, bdc)
    head = node.insert_after(head, last, emc)
    return head, emc
end

-- Marks the hyphens that line breaking may add (the glyphs in the pre
-- text of discretionaries that are not part of a word, see
-- `insert_actualtext`).
---@param head Node? Paragraph node list.
function M.mark_softhyphens(head)
    while head do
        if head.id == publisher.disc_node and head.pre then
            for g in node.traverse_id(publisher.glyph_node, head.pre) do
                local props = node.getproperty(g)
                if not (type(props) == "table" and props.logword) then
                    publisher.attribute_helpers.setprop(g, "softhyphen", true)
                end
            end
        end
        head = head.next
    end
end

-- Wraps every word that needs it (see `check_words`) in a marked content
-- sequence with its text in reading order as ActualText. The parts of a
-- word broken across lines get the matching part of the text. The hyphen
-- added at a line break gets a soft hyphen (U+00AD) as ActualText, so
-- that programs that extract the text join the word again.
-- LuaTeX writes right-to-left text in node (reading) order, only the
-- positions run from right to left, so the literals go before the first
-- and after the last glyph in any direction.
---@param head Node? Node list of a page or box.
---@return Node? head
function M.insert_actualtext(head)
    local n = head
    while n do
        local id = n.id
        if id == publisher.hlist_node or id == publisher.vlist_node then
            n.list = M.insert_actualtext(n.list)
        elseif id == publisher.glyph_node then
            local props = node.getproperty(n)
            local word = props and props.logword
            if props and props.softhyphen and not props.actualtext then
                ---@cast head Node
                head, n = wrap_actualtext(head, n, n, { 0xAD }, nil, actualtext_mode(n))
            elseif word and word.actualtext and not props.actualtext then
                -- the glyphs of the word in this list
                local first, last = n, n
                local count = 1
                local samecolor = true
                local color = node.has_attribute(n, att_color)
                local m = n.next
                while m do
                    local mid = m.id
                    if mid == publisher.glyph_node then
                        local mp = node.getproperty(m)
                        if not (mp and mp.logword == word) then
                            break
                        end
                        count = count + 1
                        last = m
                        if node.has_attribute(m, att_color) ~= color then
                            samecolor = false
                        end
                    elseif
                        mid ~= publisher.kern_node
                        and mid ~= publisher.disc_node
                        and mid ~= publisher.penalty_node
                    then
                        break
                    end
                    m = m.next
                end
                local text
                if count == word.n then
                    text = word.text
                else
                    text = wordpart_text(word, first, last)
                end
                if text then
                    -- inside the text object, unless a color change in the
                    -- word ends it. An empty text keeps the glyphs of a part
                    -- whose characters another part already has out of the
                    -- extracted text.
                    local mode = samecolor and actualtext_mode(first) or 1
                    ---@cast head Node
                    head, n = wrap_actualtext(head, first, last, text, word.lang, mode)
                else
                    n = last
                end
            end
        end
        n = n.next
    end
    return head
end

-- Slot and width of the space glyph per font id, false if the font has
-- none.
local spaceglyph_cache = {}

---@param fontid integer
---@return integer|false slot
---@return integer width
local function spaceglyph(fontid)
    local entry = spaceglyph_cache[fontid]
    if entry == nil then
        local f = fonts.used_fonts[fontid]
        if not f then
            -- fallback fonts are not in used_fonts
            for _, uf in pairs(fonts.used_fonts) do
                for _, fb in ipairs(uf.fallback_fontdefinitions or {}) do
                    if fb.fontnum == fontid then
                        f = fb
                    end
                end
            end
        end
        local slot = f and f.spaceslot
        local ch = slot and f.characters[slot]
        entry = ch and { slot, ch.width } or false
        spaceglyph_cache[fontid] = entry
    end
    if not entry then
        return false, 0
    end
    return entry[1], entry[2]
end

-- Word spaces are glue, not characters, so programs that extract text
-- from the PDF (copy and paste, search, screen readers) have to guess
-- where words end. This puts an invisible space glyph of the font of the
-- preceding text at every word space, followed by a kern of the negative
-- width, so the layout does not change. The new nodes take the attributes
-- and properties of the glue (color, link, structure element).
--
-- A forced line break (Br), a tab and an HSpace get a space as well,
-- so that the words before and after do not run together. It is
-- inserted only after text, so empty lines or an HSpace at the start of
-- a line add none.
--
-- In PDF/UA, all content is tagged or an artifact. A space between two
-- structure elements (outside of any marked content) is appended to the
-- tagged text before it, or becomes an artifact if there is none.
---@param head Node? Node list of a page or box.
---@param state? { mcdepth: integer, textbefore: boolean?, lastglyph: Node? } Marked content depth in the page so far, text since the last space, last tagged glyph.
function M.insert_interword_spaces(head, state)
    state = state or { mcdepth = 0 }
    local pdfua = publisher.options.format == "PDF/UA"
    local lastfont, lastexpansion
    local n = head
    while n do
        local id = n.id
        -- glue that separates words without being a word space
        local separator = false
        if id == publisher.glue_node and lastfont and state.textbefore then
            separator = node.has_attribute(n, att_newline) ~= nil
                or node.has_attribute(n, publisher.att_tab) ~= nil
                or publisher.attribute_helpers.getprop(n, "textseparator") == true
        end
        if id == publisher.hlist_node or id == publisher.vlist_node then
            M.insert_interword_spaces(n.list, state)
        elseif id == publisher.whatsit_node and n.subtype == publisher.pdf_literal_whatsit then
            local origin = publisher.attribute_helpers.getprop(n, "origin")
            if origin == "insert_startrole" then
                state.mcdepth = state.mcdepth + 1
            elseif origin == "insert_endrole" then
                state.mcdepth = state.mcdepth - 1
            end
        elseif id == publisher.glyph_node then
            lastfont = n.font
            lastexpansion = n.expansion_factor
            state.textbefore = true
            -- last glyph inside marked content (tagged text)
            state.lastglyph = state.mcdepth > 0 and n or nil
        elseif
            id == publisher.glue_node
            and lastfont
            and (separator or node.has_attribute(n, att_spaceglue) or node.has_attribute(n, publisher.att_tie_glue))
        then
            state.textbefore = false
            local props = node.getproperty(n)
            local slot, w = spaceglyph(lastfont)
            if slot and not (props and props.interwordspace) then
                -- In PDF/UA, a space outside of marked content or in an
                -- artifact (the dots of a leader) goes to the end of the
                -- tagged text before it, so it belongs to that structure
                -- element and screen readers see it.
                local after
                if pdfua then
                    local artifact = props and props.role == publisher.structure_tree.get_rolenum("Artifact")
                    if state.mcdepth <= 0 or artifact then
                        after = state.lastglyph
                    end
                end
                local g = node.new(publisher.glyph_node)
                ---@cast g GlyphNode
                g.font = lastfont
                g.char = slot
                g.attr = (after or n).attr
                -- The same expansion as the text before (font expansion
                -- of the line) keeps the glyphs in one PDF text run, the
                -- kern takes the expanded width.
                if lastexpansion and lastexpansion ~= 0 then
                    g.expansion_factor = lastexpansion
                    w = node.dimensions(g)
                end
                local k = node.new(publisher.kern_node)
                k.subtype = 1
                k.kern = -w
                k.attr = g.attr
                if props and not after then
                    local gp, kp = {}, {}
                    for key, v in pairs(props) do
                        gp[key] = v
                        kp[key] = v
                    end
                    node.setproperty(g, gp)
                    node.setproperty(k, kp)
                elseif not props then
                    props = {}
                    node.setproperty(n, props)
                end
                -- the glue keeps its space when the list is shipped out again
                props.interwordspace = true
                if after then
                    node.insert_after(after, after, g)
                    node.insert_after(g, g, k)
                    state.lastglyph = nil
                else
                    head = node.insert_before(head, n, g)
                    head = node.insert_before(head, n, k)
                end
                if pdfua and state.mcdepth <= 0 and not after then
                    local bmc = node.new("whatsit", "pdf_literal")
                    bmc.data = "/Artifact BMC"
                    local emc = node.new("whatsit", "pdf_literal")
                    emc.data = "EMC"
                    for _, lit in ipairs({ bmc, emc }) do
                        lit.mode = 4
                        lit.attr = n.attr
                    end
                    head = node.insert_before(head, g, bmc)
                    head = node.insert_after(head, g, emc)
                end
            end
        end
        n = n.next
    end
end

-- Inserts a glue node at the head or tail of `nodelist`.
---@param nodelist Node?
---@param head_or_tail "head"|"tail"
---@param parameter table Glue parameters (`width`, `stretch`, `shrink`, ...).
---@param origin? string Origin tag (debugging).
---@return Node nodelist
---@return Node glue The inserted glue node.
function M.add_glue(nodelist, head_or_tail, parameter, origin)
    parameter = parameter or {}

    local n = set_glue(nil, parameter)
    n.subtype = parameter.subtype or 0
    if origin then
        publisher.attribute_helpers.setprop(n, "origin", origin)
    end
    if nodelist == nil then
        return n, n
    end

    if head_or_tail == "head" then
        n.next = nodelist
        nodelist.prev = n
        return n, n
    else
        local last = node.slide(nodelist)
        last.next = n
        n.prev = last
        return nodelist, n
    end
    ---@diagnostic disable-next-line: unreachable-code
    assert(false, "never reached") -- luacheck: ignore 511
end

-- Returns a glue node that stretches and shrinks like TeX's `\hss`.
---@return Node glue
function M.hss_glue()
    return M.make_glue({ stretch = 2 ^ 16, stretch_order = 2, shrink = 2 ^ 16, shrink_order = 2 })
end

-- Returns the nodes for a leader as in CSS (`content: leader(dotted)`): a
-- glue that fills the rest of the line with copies of `str`, at least one.
-- If the material after the leader does not fit on the line, the line
-- breaks before the leader and the leader starts the next line. The line
-- before the break is not stretched (as TeX's `\hfil\penalty0\hbox{}`).
---@param str string The leader string, " " for white space.
---@param parameter table Options for `mknodes` (font, color, ...).
---@return Node head
function M.leader_nodes(str, parameter)
    local att_tbl = { color = parameter.color, hyperlink = parameter.hyperlink }
    local nobreak1 = node.new("penalty")
    nobreak1.penalty = 10000
    local hfil = set_glue(nil, { width = 0, stretch = 2 ^ 16, stretch_order = 2 })
    local breakpoint = node.new("penalty")
    breakpoint.penalty = 0
    -- keeps the leader at the start of the next line
    local emptybox = node.new("hlist")
    local nobreak2 = node.new("penalty")
    nobreak2.penalty = 10000
    local leader = set_glue(nil, { width = 0, stretch = 2 ^ 16, stretch_order = 3 })
    leader.subtype = 100
    leader.leader = M.mknodes(str, parameter)
    node.set_attribute(leader.leader, publisher.att_leaderwd, -1)
    -- the leader is at least as wide as one copy of the string
    publisher.attribute_helpers.setprop(leader, "leader_atleastone", true)
    -- text extraction sees a space here (interwordspace)
    publisher.attribute_helpers.setprop(leader, "textseparator", true)
    if publisher.options.format == "PDF/UA" then
        -- leaders are decoration
        publisher.attribute_helpers.setprop(leader, "role", publisher.structure_tree.get_rolenum("Artifact"))
    end
    -- a glue at the end of a paragraph would be removed
    local endbox = node.new("hlist")
    local list = { nobreak1, hfil, breakpoint, emptybox, nobreak2, leader, endbox }
    for i = 1, #list do
        publisher.attribute_helpers.set_attributes(list[i], att_tbl)
        if i > 1 then
            list[i - 1].next = list[i]
            list[i].prev = list[i - 1]
        end
    end
    return nobreak1
end

-- Creates a fresh glue node from a parameter table.
---@param parameter table Glue parameters (`width`, `stretch`, `shrink`, ...).
---@return Node glue
function M.make_glue(parameter)
    return set_glue(nil, parameter)
end

-- Walks `head` and propagates the surrounding glyph properties onto the
-- replacement glyphs of each disc (hyphenation) node so they pick up the
-- correct font/color when chosen.
---@param head Node
---@return nil
local function add_properties_to_discnodes(head)
    while head do
        if head.id == publisher.glyph_node and head.next and head.next.id == publisher.disc_node then
            local role = publisher.attribute_helpers.getprop(head, "role")
            local parent = publisher.attribute_helpers.getprop(head, "parent")
            local rolecounter = publisher.attribute_helpers.getprop(head, "rolecounter")
            local id = publisher.attribute_helpers.getprop(head, "id")
            if head.next.pre then
                publisher.attribute_helpers.setprop(head.next.pre, "role", role)
                publisher.attribute_helpers.setprop(head.next.pre, "parent", parent)
                publisher.attribute_helpers.setprop(head.next.pre, "rolecounter", rolecounter)
                publisher.attribute_helpers.setprop(head.next.pre, "id", id)
            end
            if head.next.post then
                publisher.attribute_helpers.setprop(head.next.post, "role", role)
                publisher.attribute_helpers.setprop(head.next.post, "parent", parent)
                publisher.attribute_helpers.setprop(head.next.post, "rolecounter", rolecounter)
                publisher.attribute_helpers.setprop(head.next.post, "id", id)
            end
            if head.next.replace then
                publisher.attribute_helpers.setprop(head.next.replace, "role", role)
                publisher.attribute_helpers.setprop(head.next.replace, "parent", parent)
                publisher.attribute_helpers.setprop(head.next.replace, "rolecounter", rolecounter)
                publisher.attribute_helpers.setprop(head.next.replace, "id", id)
            end
        end
        head = head.next
    end
end

-- Characters a line must not start with after a hyphen (UAX #14: closing
-- punctuation, exclamation, infix separators, symbols, quotation marks
-- and ellipsis).
local no_break_before = {}
for _, c in utf8.codes(",.:;!?)]}/\"'’”“‘»«›‹…") do
    no_break_before[c] = true
end

local hyphen_chars = { [45] = true, [8211] = true }

-- Returns true if the list starting with `n` ends with a hyphen glyph.
---@param n integer? Direct node.
---@return boolean
local function ends_with_hyphen(n)
    local last
    while n do
        last = n
        n = d_getnext(n)
    end
    return last ~= nil and d_getid(last) == publisher.glyph_node and hyphen_chars[d.getchar(last)] == true
end

-- Prevents a line break after a hyphen that is followed by a punctuation
-- mark, for example in "Nutzungs-, Pflege- und Wartungshinweise". The break
-- after a hyphen is either a discretionary inserted by mknodes (followed by
-- a zero glue) or an automatic discretionary created by lang.hyphenate.
---@param nodelist Node
---@return nil
function M.no_break_after_hyphen_before_punctuation(nodelist)
    ---@type integer?
    local head = d_todirect(nodelist)
    while head do
        if d_getid(head) == publisher.disc_node then
            local prev = d.getprev(head)
            local after_hyphen = (
                prev
                and d_getid(prev) == publisher.glyph_node
                and hyphen_chars[d.getchar(prev)]
                and d_getfield(head, "replace") == nil
            ) or ends_with_hyphen(d_getfield(head, "replace"))
            if after_hyphen then
                local nxt = d_getnext(head)
                local glue
                if nxt and d_getid(nxt) == publisher.glue_node then
                    glue = nxt
                    nxt = d_getnext(nxt)
                end
                if nxt and d_getid(nxt) == publisher.glyph_node and no_break_before[d.getchar(nxt)] then
                    d_setfield(head, "penalty", 10000)
                    if glue then
                        -- a glue after a discretionary is a breakpoint, a
                        -- penalty in front of it is not
                        local pen = d_new(publisher.penalty_node)
                        d_setfield(pen, "penalty", 10000)
                        -- the penalty belongs to the surrounding text, for
                        -- example a hyperlink that must not be split here
                        d_setfield(pen, "attr", d_getfield(glue, "attr"))
                        d_insert_before(head --[[@as integer]], glue, pen)
                    end
                end
            end
        end
        head = d_getnext(head)
    end
end

-- Closes a paragraph node list: adds the par-end glue, applies
-- justification settings and triggers line breaking via `do_linebreak`.
---@param nodelist Node
---@param _hsize integer? Unused; the line width is applied in `do_linebreak`.
---@param parameters table Paragraph parameters (alignment, indent, ...).
---@return nil
function M.finish_par(nodelist, _hsize, parameters)
    assert(nodelist)
    node.slide(nodelist)

    if not parameters.disable_hyphenation then
        lang.hyphenate(nodelist)
    end
    M.no_break_after_hyphen_before_punctuation(nodelist)
    -- Also without hyphenation: a soft hyphen (U+00AD) in the text is a
    -- discretionary as well.
    if publisher.options.format == "PDF/UA" then
        add_properties_to_discnodes(nodelist)
    end
    if publisher.page_helpers.logicaltextorder_active() then
        M.mark_softhyphens(nodelist)
    end

    local n = node.new("penalty")
    publisher.attribute_helpers.setprop(n, "origin", "finishpar")
    n.penalty = 10000
    local last = node.slide(nodelist)

    last.next = n
    n.prev = last

    -- mode harfbuzz sets haskerns, different kind of kerning
    n = node.kerning(nodelist)
    n = M.hbkern(n)
    -- 15 is a parfillskip
    M.add_glue(n, "tail", { subtype = 15, width = 0, stretch = 2 ^ 16, stretch_order = 2 })
end

-- The attributes a kern between glyphs takes from the glyph after it. The
-- color matters as well: a kern without it ends the color of the text, so
-- the output would switch the color off and on again at every kern, and
-- the marked content of a word (ActualText) would end there.
local kern_attributes = { att_td_line, att_td_color, att_bgcolor, att_hyperlink, att_color }

---@param kern integer Direct kern node.
---@param from integer Direct node to copy the attributes from.
local function copy_kern_attributes(kern, from)
    for _, att in ipairs(kern_attributes) do
        local val = d_has_attribute(from, att)
        if val then
            d_set_attribute(kern, att, val)
        end
    end
end

-- Inserts kern nodes between glyphs for HarfBuzz-shaped runs (font kerning
-- is applied here rather than in TeX itself).
---@param nodelist Node
---@return Node nodelist
function M.hbkern(nodelist)
    ---@type integer?
    local head = d_todirect(nodelist)
    local start = assert(head)
    local curkern = 0
    while head do
        local id = d_getid(head)
        if id == publisher.glyph_node then
            local props = d_getproperty(head)
            if props then
                local k = props.kernbefore
                if k then
                    props.kernbefore = nil
                    if k ~= 0 then
                        curkern = k
                    end
                end
            end

            if curkern ~= 0 then
                local kern = d_new(publisher.kern_node)
                d_setkern(kern, curkern)
                start = d_insert_before(start, head, kern)
                copy_kern_attributes(kern, head)
                d_setproperty(kern, d_getproperty(head))
                curkern = 0
            end
            if props then
                local k = props.kernafter
                if k and k ~= 0 then
                    curkern = k
                end
            end
        elseif id == publisher.disc_node then
            if curkern ~= 0 then
                local kern = d_new(publisher.kern_node)
                d_setkern(kern, curkern)
                -- Prepend the kern to the disc's existing replace list instead of
                -- overwriting it. lang.hyphenate turns an explicit hyphen into an
                -- automatic discretionary whose replace text holds the hyphen glyph;
                -- a blind d_setfield(head, "replace", kern) would discard that glyph
                -- and the hyphen would vanish whenever HarfBuzz kerned in front of it.
                local oldreplace = d_getfield(head, "replace")
                d_setfield(head, "replace", kern)
                if oldreplace then
                    d_setlink(kern, oldreplace)
                end
                copy_kern_attributes(kern, head)
                d_setproperty(kern, d_getproperty(head))
                curkern = 0
            end
        else
            curkern = 0
        end
        head = d_getnext(head)
    end
    return d_tonode(start)
end

-- Adjusts a linebroken paragraph for a given alignment by re-glueing
-- the line ends and replacing parfillskip with the appropriate spec.
---@param nodelist Node Linebroken paragraph (head).
---@param alignment TextformatAlignment
---@param _parent? Node Unused.
---@param direction? string Paragraph direction (`"ltr"`/`"rtl"`).
---@return Node nodelist
function M.fix_justification(nodelist, alignment, _parent, direction)
    if alignment == "start" then
        if direction == "rtl" then
            alignment = "rightaligned"
        else
            alignment = "leftaligned"
        end
    elseif alignment == "end" then
        if direction == "rtl" then
            alignment = "leftaligned"
        else
            alignment = "rightaligned"
        end
    end
    local curalignment = alignment
    if direction == "rtl" then
        if alignment == "rightaligned" then
            curalignment = "leftaligned"
        elseif alignment == "leftaligned" then
            curalignment = "rightaligned"
        end
    end

    local head = nodelist
    while head do
        -- a line with tab stops is already set from the start edge
        if head.id == 0 and not node.has_attribute(head, publisher.att_tab) then -- hlist
            -- we are on a line now. We assume that the spacing needs correction.
            -- The goal depends on the current line (par shape!)
            local goal
            if head.width == 1 then
                goal, _, _ = node.dimensions(head.glue_set, head.glue_sign, head.glue_order, head.head)
            else
                goal = head.width
            end
            local font_before_glue

            -- The following code is problematic, in tabular material. This is my older comment
            -- There was code here (39826d4c5 and before) that changed
            -- the glue depending on the font before that glue. That
            -- was problematic, because LuaTeX does not copy the
            -- altered glue_spec node on copy_list (in paragraph:format())
            -- which, when reformatted, gets a complaint by LuaTeX about
            -- infinite shrinkage in a paragraph

            for n in node.traverse(head.head) do
                if n.id == publisher.glyph_node then
                    font_before_glue = n.font
                elseif n.id == publisher.glue_node then
                    if
                        n.subtype == 0
                        and font_before_glue
                        and get_glue_value(n, "width") > 0
                        and head.glue_sign == 1
                        and not publisher.attribute_helpers.getprop(n, "hspace_fixed")
                    then
                        local fonttable = font.fonts[font_before_glue]
                        if not fonttable then
                            fonttable = font.fonts[1]
                            main.log("error", "Some font not found")
                        end
                        set_glue_values(n, {
                            width = fonttable.parameters.space,
                            shrink_order = head.glue_order,
                            stretch = 0,
                            stretch_order = 0,
                        })
                    end
                end
            end

            if curalignment == "rightaligned" or curalignment == "centered" then
                local rightskip_node = node.tail(head.head)

                -- first we remove everything between the rightskip and the
                -- last non-glue/non-penalty item
                -- the glues might contain "plus 1 fill" and the penalties are not
                -- useful
                local tmp = rightskip_node.prev
                while
                    tmp
                    and (
                        tmp.id == publisher.glue_node
                        or tmp.id == publisher.penalty_node
                        or tmp.id == publisher.dir_node
                    )
                do
                    tmp = tmp.prev
                    if tmp == nil then
                        break
                    end
                    head.head = node.remove(head.head, tmp.next)
                end

                local wd = node.dimensions(head.glue_set, head.glue_sign, head.glue_order, head.head)

                local leftskip_node
                if curalignment == "rightaligned" then
                    leftskip_node = set_glue(nil, { width = goal - wd })
                else
                    leftskip_node = set_glue(nil, { width = (goal - wd) / 2 })
                end
                head.head = node.insert_before(head.head, head.head, leftskip_node)
            end
        elseif head.id == 1 then -- vlist
            M.fix_justification(head.head, alignment, head, direction)
        end
        head = head.next
    end
    return nodelist
end

-- Returns `true` if any line in `nodelist` exceeds `wd` after line breaking.
---@param nodelist Node Vbox of lines.
---@param wd integer Target line width in sp.
---@return boolean
local function check_if_a_line_exeeds(nodelist, wd)
    local head = nodelist
    while head do
        if head.id == publisher.vlist_node then
            return check_if_a_line_exeeds(head.head, wd)
        elseif head.id == publisher.hlist_node then
            local width = node.dimensions(head.glue_set, head.glue_sign, head.glue_order, head.head)
            if width > wd + 400 then
                return true
            end
        end
        head = head.next
    end
    return false
end

-- Characters that allow a line break before and after them, roughly the
-- UAX #14 classes ID and CJ: Han, kana, CJK symbols and fullwidth forms.
-- Hangul is not included, Korean text breaks at spaces.
local cjk_ranges = {
    { 0x2E80, 0x2FFF }, -- CJK and Kangxi radicals, ideographic description
    { 0x3000, 0x30FF }, -- CJK symbols and punctuation, hiragana, katakana
    { 0x3100, 0x312F }, -- bopomofo
    { 0x3190, 0x31FF }, -- kanbun, bopomofo extended, strokes, small katakana
    { 0x3200, 0x4DBF }, -- enclosed CJK, CJK compatibility, extension A
    { 0x4E00, 0x9FFF }, -- CJK unified ideographs
    { 0xF900, 0xFAFF }, -- CJK compatibility ideographs
    { 0xFE30, 0xFE4F }, -- CJK compatibility forms
    { 0xFF00, 0xFFEF }, -- halfwidth and fullwidth forms
    { 0x1B000, 0x1B16F }, -- kana supplement and extensions
    { 0x20000, 0x3FFFF }, -- extension B and later
}

---@param cp integer
---@return boolean
local function is_cjk_char(cp)
    if cp < 0x2E80 then
        return false
    end
    for i = 1, #cjk_ranges do
        local r = cjk_ranges[i]
        if cp < r[1] then
            return false
        end
        if cp <= r[2] then
            return true
        end
    end
    return false
end

---@param str string
---@return table<integer, boolean>
local function charset(str)
    local set = {}
    for _, c in utf8.codes(str) do
        set[c] = true
    end
    return set
end

-- Line breaking rules for Chinese and Japanese (clreq, jlreq, UAX #14).
-- Closing brackets and punctuation, small kana, the prolonged sound mark and
-- iteration marks must not start a line.
local cjk_not_at_start = charset(
    "!%),.:;?]}¢°·'\"†‡›»’”‰′″℃∶‼⁇⁈⁉‧…‥⋯‐–〜～"
        .. "、。〃〆々〻〉》」』】〕〗〙〛〞〟"
        .. "ぁぃぅぇぉっゃゅょゎゕゖゝゞ゠ァィゥェォッャュョヮヵヶ・ーヽヾㇰㇱㇲㇳㇴㇵㇶㇷㇸㇹㇺㇻㇼㇽㇾㇿ"
        .. "！％），．：；？］｝｠｡｣､･ｧｨｩｪｫｬｭｮｯｰﾞﾟ﹐﹑﹒﹔﹕﹖﹗﹚﹜﹞￠"
)
-- Opening brackets and quotes and currency signs must not end a line.
local cjk_not_at_end =
    charset("$(£¥·'\"[{‘“«‹〈《「『【〔〖〘〚〝（［｛｟｢﹙﹛﹝＄￡￥")
-- Two of these in a row (…… and ——) must not be split.
local cjk_inseparable = charset("—―…‥⋯")

-- Inserts the line break opportunities for Chinese and Japanese text into
-- the paragraph `head`: between two glyphs where at least one is a CJK
-- character, unless the rules above forbid it. This works across spans, so
-- it has to run on the whole paragraph. In justified text the break is a
-- stretchable glue so that the extra space is distributed between the
-- characters; where a break is forbidden, a penalty protects the glue.
---@param head Node Paragraph node list.
---@param justified boolean
function M.insert_cjk_breaks(head, justified)
    local glyph_id = publisher.glyph_node
    local whatsit_id = publisher.whatsit_node
    local rule_id = publisher.rule_node
    local cur = head
    while cur do
        local nxt = cur.next
        if cur.id == glyph_id then
            -- skip invisible nodes between two spans (whatsits, struts)
            while nxt and (nxt.id == whatsit_id or (nxt.id == rule_id and nxt.width == 0)) do
                nxt = nxt.next
            end
            if nxt and nxt.id == glyph_id and nxt.width ~= 0 then
                local a, b = cur.char, nxt.char
                if is_cjk_char(a) or is_cjk_char(b) then
                    local allowed = not (cjk_not_at_end[a] or cjk_not_at_start[b] or (a == b and cjk_inseparable[a]))
                    if justified then
                        local after = cur
                        if not allowed then
                            local p = node.new(publisher.penalty_node)
                            p.penalty = 10000
                            head, after = node.insert_after(head, after, p)
                        end
                        local g = set_glue(nil, { stretch = 2 ^ 16 })
                        -- same attributes as the glyph, so that underline and
                        -- background color have no gaps
                        g.attr = cur.attr
                        head = node.insert_after(head, after, g)
                    elseif allowed then
                        local p = node.new(publisher.penalty_node)
                        p.penalty = 0
                        head = node.insert_after(head, cur, p)
                    end
                end
            end
        end
        cur = nxt
    end
end

-- Performs Knuth-Plass line breaking on the paragraph `nodelist` to fit
-- `hsize`. Honors `parameters` such as `tolerance`, `parshape`, hyphen
-- character overrides, language settings, etc.
---@param nodelist Node Paragraph node list (head).
---@param hsize integer Target line width in sp.
---@param parameters table Line-break parameters.
---@return Node head Linebroken vbox.
function M.do_linebreak(nodelist, hsize, parameters)
    if nodelist == nil then
        main.log("error", "No nodelist found for line breaking.")
        return publisher.drawing.box(publisher.tenmm_sp, publisher.tenmm_sp, "black")
    end

    parameters = parameters or {}
    M.finish_par(nodelist, hsize, parameters)

    local pdfignoreddimen
    pdfignoreddimen = -65536000

    local default_parameters = {
        hsize = hsize,
        emergencystretch = 0.1 * hsize,
        hyphenpenalty = 0,
        linepenalty = 10,
        pretolerance = 0,
        tolerance = 2000,
        doublehyphendemerits = 1000,
        pdfeachlineheight = pdfignoreddimen,
        pdfeachlinedepth = pdfignoreddimen,
        pdflastlinedepth = pdfignoreddimen,
        pdfignoreddimen = pdfignoreddimen,
    }

    -- This could be done with a meta table, but somehow LuaTeX 104 doesn't like it
    for k, v in pairs(parameters) do
        default_parameters[k] = v
    end

    -- Try to break the paragraph until there is no line
    -- longer than expected
    local j
    local c = 0
    local line_exceeds_right_margin = true
    while true do
        j = tex.linebreak(node.copy_list(nodelist), default_parameters)
        if not check_if_a_line_exeeds(j, hsize) then
            line_exceeds_right_margin = false
            break
        end
        default_parameters.emergencystretch = default_parameters.emergencystretch + 0.1 * hsize
        c = c + 1
        if c > 9 then
            break
        end
        node.flush_list(j)
    end

    if line_exceeds_right_margin and publisher.options.overfulllineerror ~= nil then
        if publisher.options.overfulllineerror then
            main.log("error", "Overfull line found", "page", publisher.current_pagenumber, publisher.lineinfo())
        else
            main.log("warn", "Overfull line found", "page", publisher.current_pagenumber, publisher.lineinfo())
        end
    end
    node.flush_list(nodelist)

    -- Adjust line heights. Always take the largest font in a row.
    -- Use direct node API for speed in this tight loop.
    local dhead = d_todirect(j)
    local maxlineheight
    local fam
    local _h, _d
    local lookup_fam = fonts.lookup_fontfamily_number_instance
    ---@type integer?
    local cur = dhead
    while cur do
        if d_getid(cur) == publisher.hlist_node then
            local lineheight
            maxlineheight = 0
            -- Boxes of math formulas keep their own height and depth: the
            -- 75/25 split below would cut off a deep denominator.
            local maxmathheight, maxmathdepth = 0, 0
            local head_list = d_getlist(cur)
            local adjustlineheight = true
            while head_list do
                if not lineheight then
                    lineheight = d_has_attribute(head_list, publisher.att_lineheight)
                end
                if d_has_attribute(head_list, publisher.att_dontadjustlineheight) then
                    adjustlineheight = false
                end
                local hlid = d_getid(head_list)
                if hlid == publisher.hlist_node or hlid == publisher.vlist_node then
                    local sublist = d_getlist(head_list)
                    if sublist then
                        _, _h, _d = d_dimensions(sublist)
                        local total = _h + _d
                        if total > maxlineheight then
                            maxlineheight = total
                        end
                    end
                    local props = d_getproperty(head_list)
                    -- The same for inline-block boxes of HTML text.
                    if props and (props.mathbox or props.inlineblock) then
                        -- A shifted box (a fraction placed on the math axis)
                        -- extends less above and more below the baseline.
                        local shift = d_getfield(head_list, "shift") or 0
                        local mh = d_getfield(head_list, "height") - shift
                        local md = d_getfield(head_list, "depth") + shift
                        if mh > maxmathheight then
                            maxmathheight = mh
                        end
                        if md > maxmathdepth then
                            maxmathdepth = md
                        end
                    end
                else
                    fam = d_has_attribute(head_list, att_fontfamily)
                    if fam and fam > 0 then
                        local bls = lookup_fam[fam].baselineskip
                        if bls > maxlineheight then
                            maxlineheight = bls
                        end
                    end
                end
                head_list = d_getnext(head_list)
            end
            if adjustlineheight then
                local ht, dp
                if lineheight and lineheight > 0.75 * maxlineheight then
                    ht = lineheight
                    dp = 0.25 * maxlineheight
                else
                    ht = 0.75 * maxlineheight
                    dp = 0.25 * maxlineheight
                end
                if maxmathheight > ht then
                    ht = maxmathheight
                end
                if maxmathdepth > dp then
                    dp = maxmathdepth
                end
                d_setfield(cur, "height", ht)
                d_setfield(cur, "depth", dp)
            end
        end
        cur = d_getnext(cur)
    end
    local ret = node.vpack(j)
    publisher.attribute_helpers.setprop(ret, "origin", "do_linebreak")
    return ret
end

-- Creates an empty vbox of the given dimensions.
---@param wd integer Width in sp.
---@param ht integer Height in sp.
---@return Node vbox
function M.create_empty_vbox_width_width_height(wd, ht)
    local hb = M.create_empty_hbox_with_width(wd)
    local n = set_glue(nil, { width = 0, stretch = 2 ^ 16, stretch_order = 3 })
    node.insert_after(hb, hb, n)
    n = node.vpack(n, ht, "exactly")
    node.set_attribute(n, publisher.att_dontadjustlineheight, 1)
    return n
end

-- Creates an empty hbox of the given width.
---@param wd integer Width in sp.
---@return Node hbox
function M.create_empty_hbox_with_width(wd)
    local n = set_glue(nil, { width = 0, stretch = 2 ^ 16, stretch_order = 3 })
    n = node.hpack(n, wd, "exactly")
    return n
end

-- Wraps `nodelist` in color-stack literals if `color` differs from the
-- surrounding default; passes the list through unchanged otherwise.
---@param nodelist Node
---@param color integer Color index from `colortable`.
---@return Node nodelist
function M.set_color_if_necessary(nodelist, color)
    local dontformat = node.has_attribute(nodelist, publisher.att_dont_format)

    if not color then
        return nodelist
    end

    local colorname
    if color == -1 then
        colorname = "black"
    else
        colorname = colors_module.colortable[color]
    end
    -- When we uncomment the if .. end here, the typesetting
    -- process is much slower. See #143
    if colorname == "black" then
        return nodelist
    end
    local colstart, colstop
    colstart = node.new("whatsit", "pdf_colorstack")
    colstop = node.new("whatsit", "pdf_colorstack")
    colstart.data = colors_module.colors[colorname].pdfstring
    colstop.data = ""
    colstart.command = 1
    colstop.command = 2
    colstart.stack = publisher.defaultcolorstack
    colstop.stack = publisher.defaultcolorstack

    if dontformat then
        node.set_attribute(colstart, publisher.att_dont_format, dontformat)
    end

    nodelist = node.insert_before(nodelist, nodelist, colstart)
    local last = node.tail(nodelist)
    nodelist = node.insert_after(nodelist, last, colstop)

    publisher.attribute_helpers.setprop(colstart, "origin", "setcolorifnecessary")
    publisher.attribute_helpers.setprop(colstop, "origin", "setcolorifnecessary")
    return nodelist
end

-- Sets the font family attribute on every glyph in `nodelist` that does
-- not already carry one.
---@param nodelist Node
---@param fontfamily integer Font family number.
---@return nil
function M.set_fontfamily_if_necessary(nodelist, fontfamily)
    local fam
    while nodelist do
        if nodelist.id == publisher.vlist_node or nodelist.id == publisher.hlist_node then
            fam = M.set_fontfamily_if_necessary(nodelist.list, fontfamily)
        elseif nodelist.id == publisher.glue_node and nodelist.subtype == 100 then
            fam = M.set_fontfamily_if_necessary(nodelist.leader, fontfamily)
        else
            fam = publisher.attribute_helpers.get_attribute(nodelist, "fontfamily")
            -- See #242, #235 and referenced bugs (and change 5af208f)
            if
                fam == 0
                or (
                    fam == nil
                    and nodelist.id == publisher.rule_node
                    and publisher.attribute_helpers.get_attribute(nodelist, "publisher") == 1
                )
            then
                publisher.attribute_helpers.set_attribute(nodelist, "fontfamily", fontfamily)
                fam = fontfamily
            end
        end
        nodelist = nodelist.next
    end
    return fam
end

-- Inserts hyphenation hints into a URL node list so it can break at
-- structural characters (`/`, `.`, `?`, `&`, ...).
---@param nodelist Node
---@return Node nodelist
function M.break_url(nodelist)
    local p

    local slash = string.byte("/")
    for n in node.traverse_id(publisher.glyph_node, nodelist) do
        p = node.new("penalty")

        if n.char == slash then
            p.penalty = -10
        else
            p.penalty = -5
        end
        publisher.attribute_helpers.set_attribute(
            p,
            "hyperlink",
            publisher.attribute_helpers.get_attribute(n, "hyperlink")
        )
        p.next = n.next
        if n.next and n.next.prev then
            n.next.prev = p
        end
        n.next = p
        p.prev = n
    end
    return nodelist
end

file_end("nodes.lua")

return M
