-- Image loading, dimensions and shape support.
--
--  images.lua
--  speedata publisher
--
--  For a list of authors see `git blame'
--  See file COPYING in the root directory for license info.

file_start("images.lua")

local publisher = require("publisher")

---@class images_module
local M = {}

---@class ImageInfo
---@field img table LuaTeX `img.scan` result with `xsize`, `ysize`, `transform` etc.
---@field allocate? table Optional 2D occupancy matrix (`mt[y][x] = 0|1`) plus `max_x`/`max_y`.

-- Per-process image cache, keyed by "<filename><page><box>"
---@type table<string, ImageInfo>
local images = {}

---@alias ImageDimAxis "width"|"height"

-- Resolves a length expression for an image dimension. Numeric values are
-- treated as grid units (multiplied by current grid width/height); strings
-- with explicit units (`"5mm"`) are converted via `tex.sp`. The literal
-- `"100%"` maps to the data-XML variable `__maxwidth` (width axis only).
---@param dataxml table Data XML root (used for variable lookup).
---@param len string|number|nil
---@param width_or_height ImageDimAxis
---@return integer? sp Length in scaled points, or `nil` for `nil`/`"auto"`.
function M.set_image_length(dataxml, len, width_or_height)
    if len == nil or len == "auto" then
        return nil
    elseif len == "100%" and width_or_height == "width" then
        return dataxml.vars["__maxwidth"]
    elseif tonumber(len) then
        if width_or_height == "width" then
            return publisher.current_grid:width_sp(len)
        else
            return len * publisher.current_grid.gridheight
        end
    else
        return tex.sp(len)
    end
end

-- Computes the final width/height for an image given min/max constraints.
-- Implements the CSS 2.1 algorithm at
-- https://www.w3.org/TR/CSS2/visudet.html#min-max-widths. When `stretch`
-- is true and both maxima are finite, the image grows uniformly to fit
-- within (maxwidth, maxheight).
---@param image { xsize: integer, ysize: integer, width: integer, height: integer }
---@param width integer Initial width in sp.
---@param height integer Initial height in sp.
---@param minwidth integer
---@param minheight integer
---@param maxwidth integer
---@param maxheight integer
---@param stretch boolean? Grow up to (maxwidth, maxheight) if needed.
---@return integer width
---@return integer height
function M.calculate_image_width_height(image, width, height, minwidth, minheight, maxwidth, maxheight, stretch)
    -- See https://www.w3.org/TR/CSS2/visudet.html#min-max-widths
    if stretch and maxheight < publisher.maxdimen and maxwidth < publisher.maxdimen then
        local stretchamount = math.min(maxwidth / image.xsize, maxheight / image.ysize)
        if stretchamount > 1 then
            return image.xsize * stretchamount, image.ysize * stretchamount
        end
    end

    if width < minwidth and height > maxheight then
        width = minwidth
        height = maxheight
    elseif width > maxwidth and height < minheight then
        width = maxwidth
        height = minheight
    elseif width > maxwidth and height > maxheight and maxwidth / width <= maxheight / height then
        height = math.max(minheight, maxwidth * height / width)
        width = maxwidth
    elseif width > maxwidth and height > maxheight and maxwidth / width > maxheight / height then
        width = math.max(minwidth, maxheight * width / height)
        height = maxheight
    elseif width < minwidth and height < minheight and minwidth / width <= minheight / height then
        width = math.min(maxwidth, minheight * width / height)
        height = minheight
    elseif width < minwidth and height < minheight and minwidth / width > minheight / height then
        width = minwidth
        height = math.min(maxheight, minwidth * height / width)
    elseif width > maxwidth then
        height = math.max(maxwidth * height / width, minheight)
        width = maxwidth
    elseif width < minwidth then
        height = math.min(minwidth * height / width, maxheight)
        width = minwidth
    elseif height > maxheight then
        width = math.max(maxheight * width / height, minwidth)
        height = maxheight
    elseif height < minheight then
        width = math.min(minheight * width / height, maxwidth)
        height = minheight
    end

    -- If only one of height or width was given, adjust the other to keep aspect ratio
    if height == image.height then
        if width ~= image.width then
            height = height * width / image.width
        end
    elseif width == image.width then
        if height ~= image.height then
            width = width * height / image.height
        end
    end
    return width, height
end

-- Reloads an image at a different target size. Honors the user's image
-- handler configuration (`options.extensionhandler`) and the matching
-- `publisher.resizehandler` to support external converters.
---@param filename string
---@param typ string Image type passed through to `splib.reloadimage`.
---@param width integer Target width in sp.
---@param height integer Target height in sp.
---@return any image_info Result from `splib.reloadimage`.
function M.reload_image(filename, typ, width, height)
    main.log("info", "Reload image", "width", tostring(width), "height", tostring(height), "filename", filename)
    -- The resize_handler user callback gets the first chance. When it returns
    -- nil, the resizehandler configuration applies as before.
    if publisher.usercallbacks.get("resize_handler") then
        local ext = publisher.get_extension(filename)
        local job = {
            input = filename,
            extension = ext and ext:lower() or "",
            imagetype = typ,
            width = width,
            height = height,
            outputbase = publisher.usercallbacks.outputbase(filename, "resize", width, height),
        }
        local res = publisher.usercallbacks.call("resize_handler", job)
        if res ~= nil then
            return publisher.usercallbacks.run_imagejob("resize_handler", res)
        end
    end
    local filename_extension = publisher.get_extension(filename)
    local handlername_for_extension
    local opts = publisher.options
    if opts.extensionhandler and opts.extensionhandler ~= "" then
        for _, v in ipairs(string.explode(opts.extensionhandler, ";")) do
            local _, _, ext, handler = string.find(v, "^(.*):(.*)$")
            if ext == filename_extension then
                handlername_for_extension = handler
                break
            end
        end
    end
    local rh = publisher.resizehandler[handlername_for_extension or "*"]
    return splib.reloadimage({
        filename = filename,
        imagetype = typ,
        width = width,
        height = height,
        resizehandler = rh,
    })
end

-- Backwards-compatible alias for `imageinfo`.
---@param filename string
---@param page integer?
---@param box string?
---@param fallback string?
---@param imageshape boolean?
---@return ImageInfo
function M.new_image(filename, page, box, fallback, imageshape)
    return M.imageinfo(filename, page, box, fallback, imageshape)
end

-- Verifies the actual content of an image file and converts SVG to PDF on
-- the fly via `splib.convert_svg_image`. Returns the path to use for
-- subsequent `img.scan` calls.
---@param filename string
---@return string? localfilename `nil` when the file cannot be opened or is empty.
function M.validateimagetype(filename)
    local localfilename = kpse.find_file(filename)
    if not localfilename then
        main.log("error", string.format("Image %q not found", filename))
        return nil
    end
    local f, errmsg = io.open(localfilename)
    if not f then
        main.log("error", errmsg or string.format("Cannot open image %q", localfilename))
        return nil
    end
    local whatever = f:read(5)
    f:close()
    if not whatever then
        local level = publisher.options.imagenotfounderror and "error" or "warn"
        main.log(level, "Image is empty", "filename", filename, publisher.lineinfo())
        return nil
    end
    if string.match(whatever, "<svg") then
        localfilename = splib.convert_svg_image(localfilename)
    end
    return localfilename
end

-- Image formats LuaTeX cannot embed, recognized by their first bytes. Only
-- used for a more helpful error message.
local unsupported_formats = {
    { "^GIF8", "GIF" },
    { "^II%*%z", "TIFF" },
    { "^MM%z%*", "TIFF" },
    { "^RIFF....WEBP", "WebP" },
    { "^BM", "BMP" },
    { "^%s*<", "HTML/XML" },
    { "^%%!PS", "PostScript/EPS" },
    { "^\xC5\xD0\xD3\xC6", "EPS" },
}

-- Checks whether LuaTeX can embed the file, using the same rules as
-- LuaTeX's `check_type_by_header` and `check_type_by_extension`. Anything
-- else ends the run with "unknown image type" or a fatal reader error.
---@param path string Full path of the file img.scan reads.
---@return boolean ok
---@return string? format Name of the detected unsupported format.
function M.is_supported_image(path)
    local f = io.open(path, "rb")
    if not f then
        return true -- let LuaTeX report the error
    end
    local header = f:read(12) or ""
    f:close()
    if #header >= 8 then
        if
            header:sub(1, 2) == "\xFF\xD8"
            or header:sub(5, 8) == "jP  "
            or header:sub(1, 8) == "\x89PNG\r\n\x1A\n"
            or header:sub(1, 8) == "\x97JB2\r\n\x1A\n"
            or header:sub(1, 5) == "%PDF-"
        then
            return true
        end
        -- LuaTeX's PDF reader also copes with leading garbage before the
        -- PDF header, so trust the extension here.
        local ext = publisher.get_extension(path)
        if ext and ext:lower() == "pdf" then
            return true
        end
    end
    for _, fmt in ipairs(unsupported_formats) do
        if string.match(header, fmt[1]) then
            return false, fmt[2]
        end
    end
    return false, nil
end

-- Reads the next box header of a JP2 file at the current position.
---@param f file*
---@return string? boxtype
---@return integer? boxend File offset after the box, `nil` if the box extends to the end of the file.
---@return integer? contentstart File offset of the box contents.
local function read_jp2_box(f)
    local start = f:seek()
    local hdr = f:read(8)
    if not hdr or #hdr < 8 then
        return nil
    end
    local length, boxtype = string.unpack(">I4c4", hdr)
    local headersize = 8
    if length == 1 then
        local xl = f:read(8)
        if not xl or #xl < 8 then
            return nil
        end
        length = string.unpack(">I8", xl)
        headersize = 16
    end
    if length == 0 then
        return boxtype, nil, start + headersize
    end
    if length < headersize then
        return nil
    end
    return boxtype, start + length, start + headersize
end

-- Returns the value for the `/SMaskInData` entry of a JPEG 2000 image: 1 if
-- the channel definition box (`cdef`) declares an opacity channel, 2 if it
-- declares premultiplied opacity, `nil` if there is no alpha channel or the
-- file is not a JP2 file. LuaTeX copies the file unchanged into the PDF but
-- never writes `/SMaskInData`, so viewers that follow the PDF specification
-- would ignore the alpha channel.
---@param path string Full path of the image file.
---@return integer?
function M.jp2_smaskindata(path)
    local f = io.open(path, "rb")
    if not f then
        return nil
    end
    local signature = f:read(12)
    if signature ~= "\0\0\0\12jP  \r\n\x87\n" then
        f:close()
        return nil
    end
    local value
    local boxtype, boxend, contentstart = read_jp2_box(f)
    while boxtype and boxtype ~= "jp2c" do
        if boxtype == "jp2h" then
            f:seek("set", contentstart)
            local subtype, subend, subcontent = read_jp2_box(f)
            while subtype and subend and (not boxend or subend <= boxend) do
                if subtype == "cdef" then
                    f:seek("set", subcontent)
                    local data = f:read(subend - subcontent) or ""
                    local n = #data >= 2 and string.unpack(">I2", data) or 0
                    for i = 0, n - 1 do
                        local pos = 3 + i * 6
                        if pos + 5 > #data then
                            break
                        end
                        local typ = string.unpack(">I2", data, pos + 2)
                        if typ == 1 or typ == 2 then
                            value = typ
                            break
                        end
                    end
                    break
                end
                f:seek("set", subend)
                subtype, subend, subcontent = read_jp2_box(f)
            end
            break
        end
        if not boxend then
            break
        end
        f:seek("set", boxend)
        boxtype, boxend, contentstart = read_jp2_box(f)
    end
    f:close()
    return value
end

-- Set by `imageinfo` around `img.scan` so the `find_image_file` callback
-- can use the user's fallback image for an unsupported image format.
---@type string?
M.scan_fallback = nil

-- Called by the `find_image_file` callback with the file LuaTeX is about to
-- read (after any conversion). Returns a replacement for unsupported files.
---@param asked_name string The image name as requested.
---@param path string The resolved file.
---@return string? path
function M.check_image_file(asked_name, path)
    local ok, format = M.is_supported_image(path)
    if ok then
        return path
    end
    local level = publisher.options.imagenotfounderror and "error" or "warn"
    main.log(
        level,
        "Unsupported image format",
        "filename",
        asked_name,
        "format",
        format or "unknown",
        publisher.lineinfo()
    )
    local fallback = M.get_fallback_image_name(M.scan_fallback, asked_name)
    local fallbackpath = kpse.find_file(fallback)
    if fallbackpath and fallback ~= "filenotfound.pdf" and not M.is_supported_image(fallbackpath) then
        main.log("error", "Unsupported image format", "filename", fallback)
        fallbackpath = nil
    end
    return fallbackpath or kpse.find_file("filenotfound.pdf")
end

-- Picks the file name to use when the requested image is missing. Returns
-- `filename` if it exists, the built-in `"filenotfound.pdf"` otherwise.
---@param filename string? User-provided fallback name.
---@param missingfilename string? The original missing image (for logging).
---@return string
function M.get_fallback_image_name(filename, missingfilename)
    if filename then
        main.log(
            "info",
            "Using fallback",
            "fallback",
            filename or "(filename)",
            "requested",
            missingfilename or "(empty)"
        )
        if not kpse.find_file(filename) then
            main.log("error", string.format("fallback image %q not found", filename or "<filename>"))
            return "filenotfound.pdf"
        end
        return filename
    else
        return "filenotfound.pdf"
    end
end

---@alias ImageBox "none"|"media"|"crop"|"bleed"|"trim"|"art"

-- Loads (and caches) an image. Looks for an accompanying `<file>.xml` shape
-- description if `imageshape` is true; loads it as a 2D occupancy matrix
-- so callers can fit text into the image's negative space.
---@param filename string?
---@param page integer? PDF page to load (defaults to `1`).
---@param box ImageBox? PDF box to use (defaults to `"crop"`).
---@param fallback string? File name to use if `filename` is missing.
---@param imageshape boolean? Load shape XML if present.
---@return ImageInfo info Cached entry.
function M.imageinfo(filename, page, box, fallback, imageshape)
    page = page or 1
    box = box or "crop"
    if not filename then
        main.log("error", "No filename given for image")
        filename = M.get_fallback_image_name(fallback)
    end
    if type(filename) ~= "string" then
        main.log("error", "something is wrong with the filename for the image, not a string")
        filename = M.get_fallback_image_name(fallback)
    end

    local new_name = filename .. tostring(page) .. tostring(box)

    if images[new_name] then
        return images[new_name]
    end
    main.log("info", "Searching for image", "filename", tostring(filename))
    if not kpse.find_file(filename) then
        if publisher.options.imagenotfounderror then
            main.log("error", "Image not found", "filename", filename or "???", publisher.lineinfo())
        else
            main.log("warn", "Image not found", "filename", filename or "???", publisher.lineinfo())
        end
        filename = M.get_fallback_image_name(fallback, filename)
        page = 1
    end
    main.log("info", "Load image", "filename", tostring(filename))

    local mt
    if imageshape and not string.match(filename, "^https?://") then
        local xmlfilename = string.gsub(filename, "(%..*)$", "") .. ".xml"

        if kpse.find_file(xmlfilename) then
            local xmltab, msg = publisher.xml_helpers.load_xml(xmlfilename, "Imageinfo")
            if not xmltab then
                main.log("error", msg or string.format("Cannot load image info %q", xmlfilename))
            else
                xmltab = xmltab[1]
                mt = {}
                local segments = {}
                local cells_x, cells_y
                for _, v in ipairs(xmltab) do
                    if v[".__local_name"] == "cells_x" then
                        cells_x = tonumber(v[1])
                    elseif v[".__local_name"] == "cells_y" then
                        cells_y = tonumber(v[1])
                    elseif v[".__local_name"] == "segment" then
                        local attrs = v[".__attributes"]
                        segments[#segments + 1] =
                            { tonumber(attrs.x1), tonumber(attrs.y1), tonumber(attrs.x2), tonumber(attrs.y2) }
                    end
                end
                mt.max_x = cells_x
                mt.max_y = cells_y
                for i = 1, cells_y do
                    mt[i] = {}
                    for j = 1, cells_x do
                        mt[i][j] = 0
                    end
                end
                for _, v in ipairs(segments) do
                    for x = v[1], v[3] do
                        for y = v[2], v[4] do
                            mt[y][x] = 1
                        end
                    end
                end
            end
        end
    end

    if not images[new_name] then
        if string.match(filename, ".svg$") then
            local converted = splib.convert_svg_image(filename)
            if converted == nil or converted == "" then
                filename = M.get_fallback_image_name(fallback, filename)
                page = 1
            else
                filename = converted
                main.log("info", string.format("Using converted file %q instead", filename))
            end
        end
        local validated = M.validateimagetype(filename)
        if not validated then
            validated = M.validateimagetype(M.get_fallback_image_name(fallback, filename)) or "filenotfound.pdf"
            page = 1
        end
        filename = validated
        M.scan_fallback = fallback
        local imgspec = { filename = filename, pagebox = box, page = page, keepopen = true }
        local smaskindata = M.jp2_smaskindata(filename)
        if smaskindata then
            imgspec.attr = "/SMaskInData " .. smaskindata
        end
        local image_info = img.scan(imgspec)
        M.scan_fallback = nil
        if image_info.orientation == 0 then
            -- good, no transformation
        elseif image_info.orientation == 1 then
            image_info.transform = 0
        elseif image_info.orientation == 2 then
            image_info.transform = 4
        elseif image_info.orientation == 3 then
            image_info.transform = 2
        elseif image_info.orientation == 4 then
            image_info.transform = 6
        elseif image_info.orientation == 5 then
            image_info.transform = 5
        elseif image_info.orientation == 6 then
            image_info.transform = 3
        elseif image_info.orientation == 7 then
            image_info.transform = 7
        elseif image_info.orientation == 8 then
            image_info.transform = 1
        end
        images[new_name] = { img = image_info, allocate = mt }
    end
    return images[new_name]
end

file_end("images.lua")

return M
