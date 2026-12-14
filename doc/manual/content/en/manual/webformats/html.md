---
title: "HTML"
weight: 75
type: docs
---


The speedata Publisher can process HTML content and render it to PDF. This chapter describes the different ways to use HTML and the supported features. These features are still under development and the HTML support is continuously being improved.

## Using HTML

There are several ways to include HTML content in your layout:

### Direct HTML in Output

The simplest way is to use the `<HTML>` command directly within `<Output>`:

```xml
<Output>
  <HTML>
    <h1>Heading</h1>
    <p>A paragraph with <b>bold</b> and <i>italic</i> text.</p>
    <ul>
      <li>Item 1</li>
      <li>Item 2</li>
    </ul>
  </HTML>
</Output>
```

### HTML from data with select

HTML content can come from the data file using the `select` attribute:

```xml
<Output>
  <HTML select="content" />
</Output>
```

If the HTML is stored as escaped text (e.g., `&lt;p&gt;`) or in a CDATA section, the `<HTML>` command will parse it correctly.

### HTML in Paragraph

HTML can also be used within `<Paragraph>` elements in a `<Textblock>` or `<Text>`. This is useful when you want to mix HTML with other Publisher elements:

```xml
<Record element="Paragraph">
  <PlaceObject>
    <Textblock>
      <Paragraph>
        <Value select="sd:decode-html(.)" />
      </Paragraph>
    </Textblock>
  </PlaceObject>
</Record>
```

With data containing HTML in CDATA:

```xml
<Paragraph><![CDATA[<ol><li>First item</li><li>Second item</li></ol>]]></Paragraph>
```

### XPath expansion with expand-text

When using inline HTML, you can include XPath expressions using curly braces with `expand-text="yes"`:

```xml
<Output>
  <HTML expand-text="yes">
    <p>Article <b>{@nr}</b> costs {$price} Euro.</p>
  </HTML>
</Output>
```

Use `{{` and `}}` for literal curly braces.

## Supported HTML elements

The following HTML elements are supported:

* Headings: `<h1>` to `<h6>`
* Paragraphs: `<p>`
* Text formatting: `<b>`, `<i>`, `<u>`, `<code>`, `<kbd>`, `<span>`
* Links: `<a href="...">`
* Lists: `<ul>`, `<ol>`, `<li>`
* Tables: `<table>`, `<thead>`, `<tbody>`, `<tr>`, `<th>`, `<td>`
* Line breaks: `<br>`

## CSS Styling

HTML elements can be styled using CSS. You can include CSS via the `<Stylesheet>` command:

```xml
<Stylesheet>
  h1 { color: blue; font-size: 24pt; }
  p { margin-bottom: 12pt; }
  .highlight { background-color: yellow; }
</Stylesheet>
```

Or load CSS from a file:

```xml
<Stylesheet filename="styles.css" />
```

### Supported CSS properties

The speedata Publisher supports a subset of CSS properties, including font, text and box model properties, background colors as well as list and break control.
The complete list can be found in the chapter [Using CSS]({{< relref "css" >}}); the implementation status of individual properties is shown in the [test status](#test-status).

## Lists in HTML

HTML lists (`<ul>`, `<ol>`, `<li>`) are supported. The list indentation is controlled via `padding-left` on `<ul>` or `<ol>`. The list marker (bullet, number) is placed within the indentation area.

### Marker styling with `::marker`

The CSS pseudo-element `li::marker` can be used to style the list marker. The following properties are supported:

* `content` – Custom marker text (e.g. `content: "→"`)
* `color` – Marker color
* `font-family` – Marker font family
* `font-size` – Marker font size
* `padding-right` – Gap between marker and text (default: 5pt)
* `padding-bottom` – Vertical shift of the marker upwards

### Example

```xml
<Stylesheet>
  ul { padding-left: 14pt; }
  li::marker { color: red; padding-right: 2pt; }
</Stylesheet>
```

This renders the bullet in red and reduces the gap between marker and text to 2pt.

## Tables in HTML

HTML tables are fully supported including headers and footers that repeat on page breaks:

```xml
<HTML>
  <table>
    <thead>
      <tr><th>Name</th><th>Price</th></tr>
    </thead>
    <tbody>
      <tr><td>Product A</td><td>10.00</td></tr>
      <tr><td>Product B</td><td>20.00</td></tr>
    </tbody>
  </table>
</HTML>
```

Tables can span multiple pages, with the `<thead>` content repeating at the top of each page.

## Test Status

In the repository, there is a set of HTML/CSS tests under `qa/htmloutput` that verify the various features and their support in the speedata Publisher.

### Working

* [*background-color*](https://github.com/speedata/publisher/tree/develop/qa/htmloutput/background-color) – Background color rendering with different color formats (named colors, hex, RGB)
* [*border-color*](https://github.com/speedata/publisher/tree/develop/qa/htmloutput/border-color) – Border color rendering with individual side colors and currentcolor support
* [*border-radius*](https://github.com/speedata/publisher/tree/develop/qa/htmloutput/border-radius) – Border radius rendering with uniform and individual corner radius values
* [*border-shorthand*](https://github.com/speedata/publisher/tree/develop/qa/htmloutput/border-shorthand) – Border shorthand property with various styles, widths, and colors
* [*border-style*](https://github.com/speedata/publisher/tree/develop/qa/htmloutput/border-style) – Various border styles (none, solid, dashed, dotted, double, groove, ridge, inset, outset)
* [*border-width*](https://github.com/speedata/publisher/tree/develop/qa/htmloutput/border-width) – Border width rendering in different units and with individual values per side
* [*box-margin*](https://github.com/speedata/publisher/tree/develop/qa/htmloutput/box-margin) – Margin rendering with shorthand notation and individual values per side
* [*box-padding*](https://github.com/speedata/publisher/tree/develop/qa/htmloutput/box-padding) – Padding rendering with shorthand notation and individual values per side
* [*box-width-height*](https://github.com/speedata/publisher/tree/develop/qa/htmloutput/box-width-height) – Width rendering with percentage, pixel, and em units
* [*break-after*](https://github.com/speedata/publisher/tree/develop/qa/htmloutput/break-after) – Page breaks after HTML elements
* [*break-after-chain*](https://github.com/speedata/publisher/tree/develop/qa/htmloutput/break-after-chain) – Several elements with break-after: avoid stay together with the following text
* [*break-before*](https://github.com/speedata/publisher/tree/develop/qa/htmloutput/break-before) – Page breaks before HTML elements
* [*color*](https://github.com/speedata/publisher/tree/develop/qa/htmloutput/color) – Text color rendering with different color formats
* [*defaults-origin*](https://github.com/speedata/publisher/tree/develop/qa/htmloutput/defaults-origin) – Stylesheet rules win over the built-in defaults, for example html { font-size }
* [*font-family*](https://github.com/speedata/publisher/tree/develop/qa/htmloutput/font-family) – Font families from @font-face, DefineFontfamily and LoadFontfile, regardless of upper and lower case
* [*font-size*](https://github.com/speedata/publisher/tree/develop/qa/htmloutput/font-size) – Various font size units (pt, px, em, rem, %, keywords)
* [*font-style-weight*](https://github.com/speedata/publisher/tree/develop/qa/htmloutput/font-style-weight) – Font style (italic) and font weight (bold) rendering and combinations
* [*leader*](https://github.com/speedata/publisher/tree/develop/qa/htmloutput/leader) – Leaders with content: leader() (space, dots, underscores), content after them flush right
* [*line-height*](https://github.com/speedata/publisher/tree/develop/qa/htmloutput/line-height) – Various line height values (normal, numeric, percentage, points)
* [*list-style-position*](https://github.com/speedata/publisher/tree/develop/qa/htmloutput/list-style-position) – List marker position (outside, inside)
* [*list-style-type*](https://github.com/speedata/publisher/tree/develop/qa/htmloutput/list-style-type) – Various list marker types (disc, circle, square, decimal, alpha, roman) (may require font with corresponding glyphs)
* [*orphans-widows*](https://github.com/speedata/publisher/tree/develop/qa/htmloutput/orphans-widows) – The least number of lines at the end and at the start of a page (orphans, widows)
* [*table-border*](https://github.com/speedata/publisher/tree/develop/qa/htmloutput/table-border) – Table cell borders and various formatting options
* [*table-border-collapse*](https://github.com/speedata/publisher/tree/develop/qa/htmloutput/table-border-collapse) – Differences between border-collapse separate and collapse modes
* [*tablebreak*](https://github.com/speedata/publisher/tree/develop/qa/htmloutput/tablebreak) – Multi-page table rendering with repeating table header
* [*text-align*](https://github.com/speedata/publisher/tree/develop/qa/htmloutput/text-align) – Text alignment options (left, right, center, justify)
* [*text-decoration*](https://github.com/speedata/publisher/tree/develop/qa/htmloutput/text-decoration) – Text decoration (underline, line-through, various styles and colors)
* [*vertical-align*](https://github.com/speedata/publisher/tree/develop/qa/htmloutput/vertical-align) – Superscript and subscript rendering (*check: font size*)
* [*white-space*](https://github.com/speedata/publisher/tree/develop/qa/htmloutput/white-space) – White-space handling (normal, pre)

### Known limitations

* A box with borders that breaks across pages is open at the break (like `box-decoration-break: slice`). Dashed and dotted left and right borders restart their pattern on each line.
* The margins of adjacent elements collapse (the larger one wins), the margins of parent and child don't.
* After an automatic page break the top margin of the first element is dropped, after a forced break (`break-before`) it is kept.
