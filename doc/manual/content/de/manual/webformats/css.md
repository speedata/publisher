---
title: "CSS verwenden"
weight: 74
type: docs
aliases:
  - /de/fortgeschrittenethemen/css/
---



CSS (Cascading Stylesheets) ist eine Sprache, die hauptsächlich im Web benutzt wird, um das Aussehen von Objekten zu bestimmen.
Die Idee ist, die Formatierung vom Inhalt zu trennen.
Im Web - so die reine Lehre - ist der Inhalt in HTML beschrieben, während das Aussehen mit CSS festgelegt wird.
Beim speedata Publisher ist die Trennung noch deutlicher.
Die Daten enthalten in der Regel keinerlei Informationen über das Aussehen, während das Layoutregelwerk keinerlei Informationen über die Daten hat.

CSS kommt im speedata Publisher an zwei getrennten Stellen zum Einsatz, die man auseinanderhalten muss:

1. **CSS für Layout-Befehle:** Absätze, Textblöcke, Tabellen und viele weitere Befehle im Layoutregelwerk beziehen Schrift, Farben, Abstände und Ausrichtung aus CSS-Regeln.
2. **CSS für HTML-Inhalte und Auszeichnungen in den Daten:** Inhalte, die über den Befehl [`<HTML>`]({{< relref "html" >}}) oder als Markup in Absatzinhalten verarbeitet werden, formatiert der Publisher mit dem vollen Umfang seiner HTML-Verarbeitung.

Beide Wege benutzen dieselben Stylesheets.

## Stylesheets einbinden

Ein CSS-Stylesheet kann als externe Datei vorliegen und eingebunden werden.
Alternativ kann man auch CSS-Anweisungen direkt in das Layoutregelwerk schreiben.
`<Stylesheet>` lautet der Befehl für beide Varianten:

```xml
<Stylesheet filename="style.css"/>
```

oder

```xml
<Stylesheet>
  td {
    vertical-align: top;
  }
</Stylesheet>
```

## CSS für Layout-Befehle {#css-layout}

Viele Befehle im Layoutregelwerk lassen sich mit CSS gestalten: Absätze, Textblöcke, Tabellen, Boxen, Linien, Listen und einige mehr.
Die Selektoren und die Kaskade funktionieren wie im Webbrowser.
Ein Attribut am Befehl hat Vorrang vor einer CSS-Regel; so lassen sich Vorgaben im Stylesheet bündeln und im Einzelfall überschreiben.
Mit dem Attribut [`style`](#css-style) lassen sich CSS-Angaben auch direkt an einen Befehl schreiben, zum Beispiel aus den Daten.

Ein vollständiges Beispiel: die Box erhält ihre Hintergrundfarbe über die Klasse `warn`, der Absatz seine Schriftgröße und Farbe über `paragraph.hinweis`.

```xml
<Layout xmlns="urn:speedata.de:2009/publisher/en"
  xmlns:sd="urn:speedata:2009/publisher/functions/en">

  <Stylesheet>
    .warn {
      background-color: red;
    }
    paragraph.hinweis {
      font-size: 8pt;
      color: gray;
    }
  </Stylesheet>

  <Record element="data">
    <PlaceObject>
      <Box class="warn" width="5" height="2"/>
    </PlaceObject>
    <PlaceObject>
      <Textblock>
        <Paragraph class="hinweis"><Value>Kleiner grauer Text.</Value></Paragraph>
      </Textblock>
    </PlaceObject>
  </Record>
</Layout>
```

### Elementnamen

In den Selektoren heißt ein Befehl wie sein Name in Kleinbuchstaben.
Nur `<Image>` heißt wie in HTML `img`.

| Befehl | Name im Selektor |
|---|---|
| `<Box>`, `<Circle>`, `<Frame>` | `box`, `circle`, `frame` |
| `<Image>` | `img` |
| `<Paragraph>`, `<Span>`, `<U>` | `paragraph`, `span`, `u` |
| `<PlaceObject>` | `placeobject` |
| `<Rule>` | `rule` |
| `<Table>`, `<Tablehead>`, `<Tablefoot>` | `table`, `tablehead`, `tablefoot` |
| `<Tr>`, `<Td>`, `<Tablerule>` | `tr`, `td`, `tablerule` |
| `<Textblock>` | `textblock` |
| `<Ul>`, `<Ol>`, `<Li>` | `ul`, `ol`, `li` |

Die Referenz nennt bei jedem dieser Befehle im Abschnitt „CSS“ den Namen.
Andere Befehle wie `<Record>`, `<ForAll>`, `<Loop>` oder `<Switch>` geben nichts aus und tauchen in Selektoren nicht auf.

### Selektoren

Es gelten die Selektoren aus CSS, unter anderem:

| Selektor | trifft |
|---|---|
| `td` | jede Tabellenzelle |
| `.preis` | jeden Befehl mit `class="preis"`, auch mit `class="preis aktion"` |
| `#kopf` | den Befehl mit `id="kopf"` |
| `td.preis` | Tabellenzellen mit der Klasse `preis` |
| `table.liste td` | Zellen, die in einer Tabelle mit der Klasse `liste` stehen |
| `tr > td` | Zellen, die direkt in einer Zeile stehen |
| `tr:nth-child(even)` | jede zweite Tabellenzeile (siehe [Tabellen](#css-tables)) |
| `:is(tablehead, tablefoot) td` | Zellen im Tabellenkopf und im Tabellenfuß; `:where()` wirkt genauso, zählt aber bei der Gewichtung der Regeln nicht |

Für Nachfahren-Selektoren wie `table.liste td` zählt die Verschachtelung beim Ausführen des Layouts.
Ein Absatz, der in einem `<Record>` steht und per `<ProcessNode>` aus einer Tabellenzelle aufgerufen wird, steht also in der Zelle (`td paragraph`).

Die Attribute `class` und `id` dürfen XPath-Ausdrücke in geschweiften Klammern enthalten, so kann die Klasse aus den Daten kommen:

```xml
<Tr class="{if (@angebot = 'ja') then 'aktion' else ''}">
```

### Ein Stylesheet für Layout und HTML

Alle Regeln aus allen `<Stylesheet>`-Befehlen gelten für Layout-Befehle *und* für HTML-Inhalte.
Einige Namen gibt es in beiden Welten, zum Beispiel `table`, `td`, `span`, `ul` oder `img`.
Eine Regel `td { padding: 4pt }` gilt deshalb für Tabellenzellen im Layout und in HTML-Inhalten.

Zur Trennung dienen die beiden Wurzelelemente: Layout-Befehle stehen unter dem Element `layout`, HTML-Inhalte unter `html`.

```css
layout td { padding: 2pt }   /* nur Zellen von <Td> im Layout */
html td   { padding: 4pt }   /* nur Zellen in HTML-Inhalten */
td        { color: black }   /* beide */
```

Einen Unterschied gibt es bei Rahmen von Tabellenzellen: `td { border: 1pt red }` zeichnet an `<Td>` eine Linie, in HTML-Inhalten nicht, weil dort wie im Browser ein Rahmenstil nötig ist (siehe [Rahmen von Tabellenzellen](#css-cell-borders)).
Mit `td { border: 1pt solid red }` sehen die Zellen in beiden Wegen gleich aus.

### Kaskade und Vorrang

Alle passenden Regeln gelten.
Setzen zwei Regeln dieselbe Eigenschaft, gewinnt die spezifischere (eine Id vor einer Klasse vor einem Elementnamen); bei gleicher Spezifität gewinnt die Regel, die im Stylesheet später steht.

Kommt ein Wert von mehreren Seiten, gilt diese Reihenfolge, das Stärkste zuerst:

1. Eine Angabe mit `!important` im Attribut [`style`](#css-style).
2. Eine CSS-Regel mit `!important`.
3. Das Attribut am Befehl.
4. Das Attribut `style`.
5. Die CSS-Regeln für den Befehl selbst.
6. Werte, die der Befehl von umgebenden Befehlen erbt (siehe nächster Abschnitt).
7. Die Vorgaben des Publishers, etwa das Textformat `text` und die Schriftart `text`.

Manche Attribute stehen für mehrere CSS-Eigenschaften.
Ist das Attribut gesetzt, gelten CSS-Regeln und geerbte Werte für diese Eigenschaften nicht (außer mit `!important`):

| Attribut | steht für |
|---|---|
| `textformat` | `text-align`, `text-indent`, `margin-top`, `margin-bottom`, `hyphens`, `letter-spacing`, `break-before`, `break-after`, `orphans`, `widows` |
| `fontfamily` | `font-family`, `font-size`, `line-height` |
| `color` | `color` |
| `align` (an `<Tr>` und `<Td>`) | `text-align` |

```xml
<Stylesheet>
  paragraph { color: gray }
  paragraph.wichtig { color: red !important }
</Stylesheet>
…
<Paragraph color="blue">…</Paragraph>                   <!-- blau -->
<Paragraph color="blue" class="wichtig">…</Paragraph>   <!-- rot -->
```

### Vererbung

Wie in CSS erben die inneren Befehle Schrift- und Texteigenschaften von den umgebenden.
Vererbt werden `color`, `font-family`, `font-size`, `font-style`, `font-weight`, `line-height`, `text-align`, `text-indent`, `hyphens`, `letter-spacing`, `orphans` und `widows`.
Diese Werte geben `<Textblock>`, `<Paragraph>`, `<Table>`, `<Tablehead>`, `<Tablefoot>`, `<Tr>` und `<Td>` an ihren Inhalt weiter.
Ebenso gilt eine Textauszeichnung mit `text-decoration` (zum Beispiel an einer Tabellenzelle) für den Text darin.

```xml
<Stylesheet>
  textblock.hinweis { color: gray; font-size: 8pt; text-align: right }
</Stylesheet>
…
<Textblock class="hinweis">
  <Paragraph><Value>grau, 8pt, rechtsbündig</Value></Paragraph>
  <Paragraph color="black"><Value>schwarz, 8pt, rechtsbündig</Value></Paragraph>
</Textblock>
```

Relative Angaben wie `font-size: 1.2em` beziehen sich auf die Schrift des umgebenden Befehls.
Ein Attribut ersetzt auch die geerbten Werte, für die es steht: ein Absatz mit `fontfamily="..."` erbt keine Schriftgröße, ein Textblock mit `textformat="..."` gibt keine Ausrichtung aus CSS an seine Absätze weiter.

### Das Attribut `style` {#css-style}

Alle Befehle mit dem Attribut `class` haben auch das Attribut `style`.
Es enthält CSS-Deklarationen für diesen einen Befehl, wie das gleichnamige Attribut in HTML.
So können Formatangaben direkt aus den Daten kommen:

```xml
<Tr>
  <ForAll select="Column">
    <Td style="{@style}"><Paragraph><Value select="@text"/></Paragraph></Td>
  </ForAll>
</Tr>
```

mit Daten wie

```xml
<Column style="background-color: #ffe0e0; border: 1pt solid #ff8c00" text="Achtung"/>
```

* Die Deklarationen haben Vorrang vor allen CSS-Regeln, auch vor spezifischeren.
  Eine Regel mit `!important` gewinnt gegen `style`, eine Angabe mit `!important` im `style` gewinnt gegen beide.
* Ein Attribut am Befehl hat Vorrang vor `style`, außer die Angabe im `style` ist mit `!important` markiert.
  Hier weicht der Publisher vom Browser ab, wo `style` gegen Attribute wie `width` gewinnt: Im Layoutregelwerk sind Attribute ausdrücklich gesetzte Werte und stehen auch sonst über den CSS-Regeln.
* Die Werte werden vererbt wie die aus Regeln: `<Tr style="color: red">` färbt den Text aller Zellen der Zeile.
* Kurzformen, `var()` und Variablen sind erlaubt, etwa `style="--akzent: green; border: 1pt solid var(--akzent)"`.
* Ein leerer Wert, zum Beispiel weil das Attribut in den Daten fehlt, wird ignoriert.

### Kurzformen {#css-shorthands}

Kurzformen fassen mehrere Eigenschaften zusammen.
Bei Layout-Befehlen zerlegt der Publisher die folgenden Kurzformen in ihre Einzeleigenschaften: `padding`, `margin`, `border`, `border-top` (und die anderen Seiten), `border-width`, `border-style`, `border-color`, `border-radius` und `list-style`.
Das geschieht während der Kaskade, deshalb gilt wie in CSS: Eine spätere oder spezifischere Angabe ersetzt genau die Einzeleigenschaften, die sie setzt.

```css
td { padding: 2pt; padding-left: 6pt }   /* links 6pt, sonst 2pt */
td.eng { padding: 1pt }                   /* überall 1pt, auch links */
```

Wo in der Tabelle im nächsten Abschnitt eine Einzeleigenschaft steht (zum Beispiel `padding-*` oder `border-*-width`), wirkt also auch die Kurzform.
Das Attribut `padding` an `<Table>`, `<Td>` und `<Image>` verdeckt alle vier Seiten aus CSS, außer sie sind mit `!important` markiert.

Anders als in CSS setzt eine Rahmen-Kurzform bei Layout-Befehlen nur die Teile, die sie nennt.
`td { border-right: 0.25pt }` ändert nur die Breite, Stil und Farbe bleiben, wie sie sind.
In CSS und in HTML-Inhalten setzt dieselbe Angabe den Stil auf `none` und die Farbe auf die Textfarbe zurück.

`font` und `background` werden bei Layout-Befehlen nicht zerlegt.

### Eigenschaften der Befehle

| Befehl | CSS-Eigenschaften |
|---|---|
| `paragraph` | `color`, `background-color`, `font-family`, `font-size`, `font-weight`, `font-style`, `text-decoration` (`underline`, `overline`, `line-through`, auch mit Stil und Farbe), `line-height`, `text-align`, `text-indent`, `hyphens`, `letter-spacing`, `margin-top`, `margin-bottom`, `break-before`, `break-after`, `orphans`, `widows` |
| `textblock` | die vererbten Eigenschaften (siehe oben) sowie `width`, `column-count`, `column-gap` |
| `table` | die vererbten Eigenschaften, `padding` und `padding-*` (Vorgabe für alle Zellen), `border-collapse` |
| `tablehead`, `tablefoot` | die vererbten Eigenschaften |
| `tr` | die vererbten Eigenschaften, `background-color`, `vertical-align` |
| `td` | die vererbten Eigenschaften, `vertical-align`, `background-color`, `padding-*`, `border-*-width`, `border-*-style`, `border-*-color` (siehe [Rahmen von Tabellenzellen](#css-cell-borders)), `transform` (nur `rotate()`) bzw. `rotate` für das Attribut `rotate` sowie `background-text` und die übrigen Hintergrund-Attribute |
| `tablerule` | `height` (Linienstärke), `background-color` (Farbe), `rule-start` |
| `span` | `background-color`, `background-padding-top`, `background-padding-bottom`, `letter-spacing` |
| `u` | `border-style` (`dashed` für eine gestrichelte Linie) |
| `ul`, `ol` | `color`, `list-style-type`, `list-style-position`, `padding-left`; für das Aufzählungszeichen `li::marker` mit `content`, `color` und `padding-right` |
| `box` | `background-color`, `padding-*` |
| `circle` | `background-color`, `color` (Rahmenfarbe) |
| `frame` | `border-*-radius` (auch als `border-radius`) |
| `img` | `padding`, `padding-*` |
| `placeobject` | `background-color` |
| `rule` | `height` (Linienstärke), `background-color` (Farbe) |

Kurzformen wie `padding`, `border` oder `list-style` wirken überall, wo ihre Einzeleigenschaften stehen (siehe [Kurzformen](#css-shorthands)).
Die Befehlsreferenz vermerkt bei jedem Attribut, das einer CSS-Eigenschaft entspricht, deren Namen (zum Beispiel „CSS-Eigenschaft: background-color“ bei `<Box>`).

`font-family` nennt eine Schriftfamilie aus [`<DefineFontfamily>`]({{< relref "/reference/commands/definefontfamily" >}}), eine Schrift aus `@font-face` oder [`<LoadFontfile>`]({{< relref "/reference/commands/loadfontfile" >}}) oder eine der allgemeinen Familien `serif`, `sans-serif` und `monospace`.
Mehrere Namen, durch Kommas getrennt, werden der Reihe nach probiert.
Groß- und Kleinschreibung spielt bei den Namen keine Rolle.
Mit `font-size` oder `line-height` entsteht bei Bedarf eine neue Schriftfamilie; vorher muss keine passende definiert werden.
Bei `@font-face` bestimmt `font-weight` den Schnitt: `bold` oder ein Zahlenwert ab 600 ergibt den fetten Schnitt, `normal` oder ein kleinerer Wert den normalen.
`font-style: italic` oder `oblique` ergibt den kursiven Schnitt.
Hat eine Familie keinen normalen Schnitt, zum Beispiel weil nur `font-weight: 900` deklariert ist, wird ein vorhandener Schnitt auch für normalen Text verwendet.

```xml
<Stylesheet>
  @font-face { font-family: "Zitat"; src: local("CrimsonPro-Regular") }
  @font-face { font-family: "Zitat"; font-weight: bold; src: local("CrimsonPro-Bold") }
  paragraph.zitat { font-family: Zitat, serif; font-size: 11pt; line-height: 14pt }
</Stylesheet>
```

### Tabellen {#css-tables}

Mit CSS lässt sich das Aussehen einer Tabelle vom Aufbau trennen.
Die Befehle enthalten dann nur noch Klassen, Farben, Schrift und Ausrichtung stehen im Stylesheet:

```xml
<Stylesheet>
  table.preise { font-size: 9pt; padding: 2pt 4pt }
  table.preise tablehead td { color: white; font-weight: bold }
  table.preise tablehead tr { background-color: #37586e }
  table.preise tr:nth-child(even) { background-color: #e6edf1 }
  table.preise td:first-child { font-weight: bold }
  table.preise td:nth-child(5) { text-align: right }
  table.preise tr.aktion { color: #a33a2a }
</Stylesheet>
```

![Eine Preisliste, die ihr Aussehen aus CSS bezieht](/img/css-zebratable.png)

Für Zeilen und Zellen gibt es die Pseudoklassen `:first-child` und `:nth-child()` mit `even`, `odd` und Formeln wie `3n+1`:

* Bei `tr` zählt die Position der Zeile.
  Die Zeilen im Tabellenkopf, im Tabellenfuß und im Rumpf werden getrennt gezählt, so beginnen die Zebrastreifen im Rumpf unabhängig vom Kopf.
* Bei `td` zählt die Position der Zelle in der Zeile.
  Eine Zelle mit `colspan` zählt einfach, wie in HTML.
* `:last-child` und `:nth-last-child()` wirken nicht, weil die folgenden Zeilen und Zellen beim Auswerten noch nicht bekannt sind.
  Andere Befehle als `<Tr>` und `<Td>` kennen ihre Position nicht.

Die Position gilt für die ganze Tabelle, nicht für die Seite: Bricht die Tabelle um, setzen sich die Zebrastreifen auf der nächsten Seite fort.
Sollen sie auf jeder Seite neu beginnen, hilft `sd:alternating()` mit `eval-on-split` (siehe [Abwechselnde Zeilenfarben]({{< relref "/manual/tables#abwechselnde-zeilenfarben" >}})).
Ein Tabellenkopf, der auf jeder Seite neu ausgewertet wird, behält die Regeln der Tabelle.

Das vollständige Beispiel liegt im [Beispiele-Repository](https://github.com/speedata/examples/tree/master/technical/csstable).

#### Rahmen von Tabellenzellen {#css-cell-borders}

Zellen erhalten ihre Rahmen über `border` und die Einzeleigenschaften `border-*-width`, `border-*-style` und `border-*-color` oder über die Attribute `border-top`, `border-top-color` usw. an `<Td>`:

```xml
<Stylesheet>
  table.liste td { border-bottom: 0.5pt solid #999 }
  table.liste tablehead td { border-bottom: 1pt solid black }
</Stylesheet>
```

* Ohne Rahmenstil zeichnet `<Td>` eine durchgezogene Linie, `td { border: 1pt red }` ergibt also einen roten Rahmen.
  Im Browser und bei Tabellenzellen in HTML-Inhalten wird ein Rahmen ohne Stil dagegen nicht gezeichnet.
* `none` und `hidden` entfernen den Rahmen einer Seite.
  Bei `border-collapse: collapse` entfernt `hidden` auch den Rahmen der Nachbarzelle an dieser Kante.
  Ein Attribut wie `border-top="1pt"` hat Vorrang vor `none` oder `hidden` aus einer Regel, außer mit `!important`.
* `solid`, `dashed`, `dotted` und `double` werden gezeichnet.
  Die Striche und Punkte beginnen am Rand der Tabelle und laufen über alle Zellen im selben Takt, sodass eine gestrichelte Tabellenlinie gleichmäßig aussieht.
  Eine doppelte Linie braucht mindestens 3pt Breite, damit zwei Linien zu erkennen sind.
* `groove`, `ridge`, `inset` und `outset` werden vorerst als durchgezogene Linie gezeichnet, der Publisher gibt dazu eine Warnung aus.
* Bei `border-collapse: collapse` und unterschiedlichen Rahmen an einer gemeinsamen Kante gewinnt wie in CSS der breitere Rahmen, bei gleicher Breite der Stil in der Reihenfolge `double`, `solid`, `dashed`, `dotted`, sonst die Zelle links bzw. oben.
  Der gewinnende Rahmen bestimmt Stil und Farbe der Kante.
  Sind beide Rahmen durchgezogen (oder ohne Stil), zeichnet wie bisher jede Zelle ihre Hälfte der Linie in ihrer eigenen Farbe.
* `currentcolor` als Rahmenfarbe ist die Textfarbe der Zelle aus CSS, sonst Schwarz.

## CSS für HTML-Inhalte und Auszeichnungen in den Daten

HTML-Inhalte (siehe das Kapitel [HTML]({{< relref "html" >}})) und Absatzinhalte mit Auszeichnungen werden intern von derselben HTML-Verarbeitung gesetzt.
Die eingebundenen Stylesheets gelten deshalb auch für diese Inhalte.
Wie ein Browser hat die HTML-Verarbeitung eingebaute Voreinstellungen, zum Beispiel die Grundschrift `sans-serif` in 10pt, fette Überschriften und Außenabstände für Absätze.
Jede Regel aus den Stylesheets gewinnt gegen diese Voreinstellungen, unabhängig von ihrer Spezifität. So ändert zum Beispiel `html { font-size: 12pt }` die Grundschrift.

Textauszeichnungen in den Daten funktionieren wie folgt:

```xml
<p>Text, Text, Text <b>Fettdruck</b>, Text Text</p>
```

Der Publisher sorgt dafür, dass der Text innerhalb  des Elements `b` in Fettdruck erscheint.

Man kann auch eigene Elemente mit CSS-Stilen versehen.
Wenn man z. B. folgende Daten hat

```xml
<data>hello <green>green</green> world</data>
```

kann man mit CSS das Element einfärben:

```xml
<Layout
  xmlns="urn:speedata.de:2009/publisher/en"
  xmlns:sd="urn:speedata:2009/publisher/functions/en">

  <Stylesheet>
    green {
      color: green;
    }
  </Stylesheet>

  <Record element="data">
    <PlaceObject>
      <Textblock>
        <Paragraph>
          <Value select="."/>
        </Paragraph>
      </Textblock>
    </PlaceObject>
  </Record>
</Layout>
```

![Elemente in Daten kann man nun einfärben](/img/32-hellogreenworld.png)

Neben der Farbe lassen sich auf diesem Weg auch weitere Eigenschaften setzen, zum Beispiel `font-weight: bold`, `font-style: italic`, `text-decoration: underline` und `background-color`.
Die Schrift des Absatzes bleibt dabei maßgeblich: `font-size` allein wirkt in Absatzinhalten nur, wenn das verwendete Textformat `cssfontsize="yes"` gesetzt hat (siehe [`<DefineTextformat>`]({{< relref "/reference/commands/definetextformat" >}})).
Ein Element mit eigener `font-family` wird in dieser Schrift gesetzt, und zwar in der Größe des Absatzes, sofern `font-size` am Element nichts anderes angibt.
So lassen sich zum Beispiel Symbole aus einer Icon-Schrift in den Text einfügen, siehe die Anleitung [Icons aus einer Icon-Schrift]({{< relref "/howto/icons" >}}).

### Unterstützte CSS-Eigenschaften

Die folgenden Eigenschaften werden bei der HTML-Verarbeitung ausgewertet:

* Schrift: `font-family`, `font-size`, `font-style`, `font-weight` (`bold`, `normal` oder Zahlenwerte, ab 600 fett).
  `font-family` findet dieselben Namen wie bei den Layout-Befehlen (siehe [Eigenschaften der Befehle](#eigenschaften-der-befehle)), also auch Familien aus `<DefineFontfamily>`; deren Schnitte werden in der Größe aus `font-size` gesetzt.
  Ist keiner der Namen bekannt, erscheint eine Warnung und der Text wird in der serifenlosen Standardschrift gesetzt.
* Text: `color`, `text-align`, `text-decoration` (bzw. `text-decoration-line` mit `underline`, `overline` und `line-through`, `text-decoration-style` mit `solid`, `double`, `dotted`, `dashed` und `wavy`, `text-decoration-color`), `line-height`, `white-space` (`normal`, `pre`), `vertical-align` (`super`, `sub`) und `hyphens` (`none` bzw. `manual` schaltet die Silbentrennung aus)
* Box-Modell: `margin-*`, `padding-*`, `border-*` (Breite, Stil und Farbe je Seite sowie `border-radius` je Ecke), `width`, `height`.
  Ein Rahmen braucht wie im Browser einen Stil, `border: 1pt black` zeichnet nichts.
  An Tabellenzellen werden `groove`, `ridge`, `inset` und `outset` vorerst als durchgezogene Linie gezeichnet (siehe [Rahmen von Tabellenzellen](#css-cell-borders)).
* Hintergrund: `background-color`
* Listen: `list-style-type`, `list-style-position`, `list-style` sowie das Pseudoelement `li::marker` (`content`, `color`, `font-family`, `font-size`, `padding-right`, `padding-bottom`)
* Pseudoelemente `::before` und `::after` an Block- und Inline-Elementen: `content` sowie `color`, `font-family`, `font-style` und `font-weight`; bei Blockelementen für `::before` zusätzlich `width` und `margin-left`. Das Pseudoelement erbt die Eigenschaften seines Elements.
  `content` kann Zeichenketten und Füller mit `leader()` enthalten, siehe [Füller](#css-leader).
* Tabellen: `border-collapse`
* Umbruch: `break-before`, `break-after`, `orphans` und `widows` (Mindestzahl der Zeilen eines Absatzes am Ende und am Anfang einer Seite, Vorgabe 2)

Eine Angabe mit `!important` gewinnt gegen die übrigen Regeln und gegen das Attribut `style`.

Nicht jede Eigenschaft ist in jeder Situation vollständig umgesetzt.
Den aktuellen Stand einzelner Eigenschaften dokumentiert der [Teststatus im HTML-Kapitel]({{< relref "html#teststatus" >}}).

### Füller mit `leader()` {#css-leader}

Ein Füller füllt den Rest der Zeile auf, so dass der Inhalt danach am rechten Rand steht.
Er steht in `content` eines Pseudoelements, zusammen mit Zeichenketten: `leader(space)` füllt mit Leerraum, `leader(dotted)` mit Punkten, `leader(solid)` mit Unterstrichen und `leader("-")` mit der angegebenen Zeichenkette.
Der Füller ist mindestens eine Zeichenkette breit.
Passt der Inhalt nach dem Füller nicht mehr in die Zeile, kommen Füller und Inhalt rechtsbündig in die nächste Zeile; die Zeile davor wird auch im Blocksatz nicht gesperrt.

```xml
<Stylesheet>
  .mahlzeiten { padding-left: 4mm }
  .mahlzeiten::before { content: leader(space) }
  .toc a::after { content: leader(dotted) " 12" }
</Stylesheet>
…
<p>… und an Menschen vorbeifahren. <span class="mahlzeiten">(F/M)</span></p>
```

Das Kürzel „(F/M)“ steht rechtsbündig am Ende der letzten Zeile oder, wenn es dort keinen Platz mehr hat, rechtsbündig in einer eigenen Zeile.
Der Abstand `padding-left` sorgt für einen Mindestabstand zum Text.
Im Layout entspricht das [`<HSpace>`]({{< relref "/reference/commands/hspace" >}}).

## CSS-Variablen {#css-variables}

Mit CSS-Variablen (Custom Properties) legt man einen Wert einmal fest und benutzt ihn an vielen Stellen, etwa eine Hausfarbe oder einen Standardabstand.
Eine Variable ist eine Eigenschaft, deren Name mit zwei Bindestrichen beginnt.
`var()` setzt ihren Wert ein.

```xml
<Stylesheet>
  :root {
    --hausfarbe: #c00;
    --abstand: 2mm;
  }
  paragraph.titel { color: var(--hausfarbe) }
  td { padding: var(--abstand) 0 }
  table.kompakt { --abstand: 1mm }
  html h2 { color: var(--hausfarbe) }
</Stylesheet>
```

Variablen gelten für Layout-Befehle und HTML-Inhalte gleichermaßen:

* `:root` trifft die Wurzel beider Wege (`layout` und `html`). Variablen, die dort stehen, gelten überall.
* Variablen werden immer vererbt, an jeden Befehl und jedes HTML-Element im Inneren. Ein innerer Befehl kann sie überschreiben: Mit `table.kompakt { --abstand: 1mm }` erhalten alle Zellen dieser Tabelle den kleineren Abstand.
* HTML-Inhalte in einem Absatz oder im Befehl `<HTML>` erben die Variablen der umgebenden Layout-Befehle. Mit `td.warnung { --hausfarbe: orange }` erscheint auch eine Überschrift `h2` im HTML-Inhalt dieser Zelle orange.
* Ein zweites Argument gibt einen Ersatzwert an, falls die Variable nicht definiert ist: `color: var(--akzent, black)`. Der Ersatzwert darf selbst `var()` enthalten.
* Variablen dürfen auf andere Variablen verweisen (`--rahmen: 1pt solid var(--hausfarbe)`) und in Kurzschreibweisen stehen (`padding: var(--abstand) 0`).
* Groß- und Kleinschreibung zählen: `--Farbe` und `--farbe` sind zwei verschiedene Variablen.
* Das Attribut `style` in HTML-Inhalten und an Layout-Befehlen kann Variablen setzen und benutzen.

Kann der Publisher eine Variable nicht einsetzen, weil sie nicht definiert ist und kein Ersatzwert angegeben ist oder weil Variablen im Kreis aufeinander verweisen, ignoriert er die Deklaration und gibt eine Warnung aus.
Es gilt dann, was ohne diese Deklaration gelten würde: eine andere passende Regel, das Attribut oder der geerbte Wert.
Ein Webbrowser verhält sich hier anders, er setzt die Eigenschaft auf den geerbten Wert oder den Anfangswert zurück.

`var()` wirkt nur in den Werten der Eigenschaften im Stylesheet.
In den Attributen der Layout-Befehle (`<Td padding="var(--abstand)">`) gibt es kein `var()`, dafür gibt es XPath-Ausdrücke und Variablen im Layoutregelwerk.
Nicht unterstützt werden `@property`, `env()` und `calc()` sowie `var()` in `@page`, `@font-face` und `@media`.
