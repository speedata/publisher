---
title: "Accessibility / tagged PDF"
weight: 81
type: docs
aliases:
  - /en/advancedtopics/accessibility/
---



## What is tagged PDF?

Tagged PDF is an extension of the PDF file with a logical structure of the content. The tags are used to determine the role of the object to be output, e.g. level 1 heading, a paragraph or an image. This is mainly used to create accessible PDFs, i.e. PDFs that are optimized for screen readers or similar output devices.

For accessible PDFs, not only the technical side must be taken into account (this is what the speedata Publisher is for), but also the logical structure must be created sensibly. For example, images must be output with an alternative text, otherwise their use is restricted.

## Example

In the following example, the document is not further divided into sub structures. A heading (H1) and an image (Figure) are output in this section.

```xml
<Layout xmlns="urn:speedata.de:2009/publisher/en"
	xmlns:sd="urn:speedata:2009/publisher/functions/en">

  <PDFOptions format="PDF/UA" />

  <StructureElement role="Document" id="doc" />

  <Record element="data">
    <PlaceObject>
      <Textblock>
        <Bookmark level="1" select="'My image collection'"/>
        <Paragraph role="H1" parent="doc">
          <Value>My image collection</Value>
        </Paragraph>
      </Textblock>
    </PlaceObject>

    <PlaceObject>
      <Image parent="doc"
             description="an ocean"
             file="ocean.pdf"
             width="4cm" />
    </PlaceObject>
  </Record>
</Layout>
```

## Hierarchical structure

By default, the role "Document" is defined with the ID `doc`. This corresponds to the following structure:

```xml
<StructureElement role="Document" id="doc" />
```

There are two ways to define further structures. Either these are defined in a nested manner (both examples create the same structure):

```xml
<StructureElement role="Document">
	<StructureElement role="Art">
		<StructureElement role="Sect" id="sect1a1"/>
		<StructureElement role="Sect" id="sect2a1"/>
	</StructureElement>
	<StructureElement role="Art">
		<StructureElement role="Sect" id="sect1a2"/>
		<StructureElement role="Sect" id="sect2a2"/>
	</StructureElement>
</StructureElement>
```

or you can use the parent attribute:

```xml
<StructureElement role="Document" id="doc" />
<StructureElement role="Art" id="art1" parent="doc" />
<StructureElement role="Art" id="art2" parent="doc" />
<StructureElement role="Sect" id="sect1a1" parent="art1"/>
<StructureElement role="Sect" id="sect2a1" parent="art1"/>
<StructureElement role="Sect" id="sect1a2" parent="art2"/>
<StructureElement role="Sect" id="sect2a2" parent="art2"/>
```

This allows the document to be structured dynamically based on the data.

The `id` attribute is necessary to specify the parent structure for paragraphs and images. In the example above, both elements are output in the `Sect` section.

## Roles (tag names)

The following role names (tags) are defined in the speedata Publisher. Others can be added on request:

Art, Artifact, Div, Document, Figure, H1, H2, H3, H4, H5, H6, Lbl, Link, P, Part, Sect, Span, Table, TD, TH, TOC, TOCI, TR.

## Order of the structure elements

The hierarchical structure is created in the order in which they are output in the Publisher. This means that objects that are output first appear higher in the structure. However, if you want to output an H1 heading after other objects, for example, it will appear further down in the document structure. To change the order, you can specify the position in the command (attribute `structpos`). The specification `top` (or equivalent `1`) inserts the paragraph at the first position in the structure, below the specified parent ID (section in the example below). Alternatively, a different position can be specified, but it must be smaller than the number of current child elements.

## ‘Unimportant’ texts and images

Texts and images that should not appear in the hierarchy can be marked as an artifact (role).

## Language

Screen readers choose the voice by the language of the text. The main language of the layout (`<Options mainlanguage="...">`) becomes the language of the document. A paragraph in another language gets its language with the attribute `language`, for example `<Paragraph role="P" language="Arabic">`; in PDF/UA mode the Publisher writes it to the structure element of the paragraph. Use the language of most of the text as the main language and mark the other parts. This also keeps the PDF smaller, because only text in a language other than the main language needs a language entry.

To give several paragraphs the same language, set `language` on the surrounding `<Textblock>` or `<Text>`, for example `<Output><Text language="en">…</Text></Output>`. It applies to all paragraphs inside, also within `<ForAll>` or `<Switch>`. A paragraph with its own `language` keeps its language.

Besides the languages listed under [`<Options>`]({{< relref "/reference/commands/options" >}}), `language` and `mainlanguage` accept any language code in BCP 47 form, also with a script or region, for example `ckb`, `ur-Arab` or `sr-Latn`. The Publisher writes the code to the PDF as it is. For a language without hyphenation patterns, the text is not hyphenated, and the Publisher shows a warning.

A word or a passage within a paragraph gets its own language with `<Span>`, for example `<Span language="el">`. In PDF/UA mode, a span in a language other than the language of its paragraph becomes a structure element of its own (role `Span`) with the language. This also applies to the main language: in an English paragraph within a Spanish document, `<Span language="es">` is marked as Spanish. The font must contain the letters of that language.

## Inline elements

Text in `<Span>` (without a role or another language), `<B>`, `<I>`, `<U>` and `<Fontface>` is part of the paragraph, in the order of the text. A link (`<A>`) becomes a `Link` element within the paragraph. A `<Span>` with a role, for example `<Span role="Span">`, becomes an element of its own.

## Initial as a heading

An [`<Initial>`]({{< relref "/reference/commands/initial" >}}) is part of the paragraph. With the attribute `role`, it becomes an element of its own right before the paragraph. This way, screen readers announce a chapter number as a heading, while the number stays in the paragraph for the layout:

```xml
<Paragraph>
  <Initial fontfamily="chapter" role="H2"><Value select="@chapter" /></Initial>
  <Value select="text" />
</Paragraph>
```

With `actualtext`, the initial gets a text for screen readers, for example `actualtext="Chapter 1"` for the chapter number 1. If this text is in a language other than the document, give the language with the attribute `language`, for example `<Initial role="H2" actualtext="Chapter 1" language="en-US">` in a Bengali Bible. Screen readers then read the text with a voice for this language.

## Alternative texts and image descriptions

Images should be provided with a description so that this appears in the hierarchy instead of the image. For paragraphs, it is also possible to insert the ‘real text’ (actual text). This is displayed in the hierarchy instead of the text within `<Value>`.

The description of an image has the language of the document. If it is in another language, give the language with the attribute `language` of `<Image>`, for example `<Image description="Adam and Eve expelled from Eden" language="en-US" …/>` in an Arabic document. Screen readers then read the description with a voice for this language. The description of a link (`<A description="…">`) has the language of the link text.

## From the examples repository

This layout can also be found in the [examples repository](https://github.com/speedata/examples/tree/master/accessibility) and creates a PDF/UA-compliant PDF that fulfils the requirements for accessibility. Below the top level Document there is a section Sect, which contains a heading, a paragraph without special features and a paragraph with a hyperlink, as well as an image.

(Run the speedata Publisher with `sp --dummy`, as variable data is not used here).

```xml
<Layout xmlns="urn:speedata.de:2009/publisher/en"
	xmlns:sd="urn:speedata:2009/publisher/functions/en">
  <PDFOptions format="PDF/UA" />

  <StructureElement role="Document">
    <StructureElement role="Sect" id="section" />
  </StructureElement>

  <Record element="data">
    <PlaceObject>
      <Textblock>
        <Paragraph role="H1" parent="section">
          <B>
            <Value>A very short story</Value>
          </B>
        </Paragraph>
        <Paragraph role="P" parent="section">
          <Value>Once upon a time....</Value>
        </Paragraph>
        <Paragraph role="P" parent="section">
          <Value>This is a </Value>
          <A href="https://www.speedata.de"
             description="link to speedata.de">
            <Value>link to speedata.de</Value>
          </A>
          <Value>.</Value>
        </Paragraph>
      </Textblock>
    </PlaceObject>
    <PlaceObject>
      <Image
          width="8"
          file="ocean.pdf"
          parent="section"
          description="An image of an ocean" />
    </PlaceObject>
  </Record>
</Layout>
```

The output from the layout above is as expected.
![ay11output.png](/img/ay11output.png)

Various tools can be used to check the structure of the document:

![ay11structure.png](/img/ay11structure.png)

![ay11acrobat.png](/img/ay11acrobat.png)

You can use [pdfuaanalyze](https://github.com/speedata/pdfuaanalyze) to display the structure as an XML tree.

```xml
<Document>
  <Sect>
    <H1></H1>
    <P></P>
    <P>
      <Link></Link>
    </P>
    <Figure></Figure>
  </Sect>
</Document>
```

The speedata Publisher can also dump the structure tree to an XML file by using the `Trace` command with the attribute `dump-structtree` (all Trace switches are listed in the chapter [Troubleshooting / Debugging]({{< relref "troubleshooting" >}})):

```xml
<Trace dump-structtree="yes" />
```

This writes the file `publisher-struct.xml` which contains the structure tree of the PDF document. This is useful for debugging and for automated testing of the document structure.

## Spaces between words

In the PDF, the space between two words is just a gap, not a character. Programs that extract the text (screen readers, copy and paste, search) have to guess where a word ends, and some of them run the words together. In PDF/UA mode, the Publisher therefore puts an invisible space character into every space between words. The layout does not change. With `<PDFOptions interwordspace="yes">` you can switch this on for other PDFs as well, with `interwordspace="no"` you can switch it off.

## Reading order of words

In some scripts, the glyphs of a word do not give the right text: in Indic scripts, where some vowel signs stand before the consonant they follow in the text, and with ligatures that have no code of their own, for example the Arabic lam-alef. Programs that extract the text then get such words wrong. In PDF/UA mode, the Publisher therefore stores the text of these words once more in reading order (as *ActualText*), together with their language if it differs from the language of the document. When a word is broken across two lines, each part gets its part of the text. The hyphen added at a line break is marked as a soft hyphen, so that programs join the word again. The layout does not change, the PDF gets a little larger. With `<PDFOptions logicaltextorder="yes">` you can switch this on for other PDFs as well, with `logicaltextorder="no"` you can switch it off.

Right-to-left text (Arabic, Hebrew) is already in reading order in the PDF and needs no ActualText. Programs that read the text through the document structure, such as screen readers or the export as accessible text in Adobe Acrobat, get it right. Programs that put the text together only from the position of the glyphs on the page, for example when copying and pasting, sometimes output right-to-left words in reverse order.

## Checking the document

The following programs can be used to check accessibility:

* [PAC (PDF accessibility checker)](https://pac.pdf-accessibility.org/de)
* Adobe Acrobat
* [Vera PDF](https://verapdf.org)
* [pdfuaanalyze](https://github.com/speedata/pdfuaanalyze) shows the structure of the document as XML.

## Known limitations

The current issues can be viewed [on GitHub](https://github.com/speedata/publisher/issues?q=is%3Aissue+is%3Aopen+label%3APDF%2FUA).

