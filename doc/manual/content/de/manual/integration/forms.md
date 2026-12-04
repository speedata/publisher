---
title: "Formulare"
weight: 80
type: docs
---

Der Publisher erzeugt ausfüllbare PDF-Formulare: Textfelder, Checkboxen, Radiobuttons und Auswahlfelder. Der Empfänger füllt das PDF in einem gewöhnlichen PDF-Viewer aus, speichert es und schickt es zurück. Die Werte lassen sich danach mit Werkzeugen wie `pdfcpu` oder `pdftk` maschinell auslesen.

Der Vorteil gegenüber einem von Hand gebauten Formular liegt in den Daten: Felder werden aus den Daten vorbelegt, ihre Anzahl folgt den Daten (eine Zeile je Artikel), und die Feldnamen lassen sich so vergeben, dass der Rücklauf wieder den Datensätzen zugeordnet werden kann. Ein vollständiges Beispiel mit Auswertung zeigt das Rezept [Bestellformular aus den Daten]({{< relref "/howto/orderform" >}}).

## Feldarten

Alle Felder entstehen mit [`<Formfield>`]({{< relref "/reference/commands/formfield" >}}), die Art bestimmt `type`:

| `type` | Feld | Wert in den Formulardaten |
|---|---|---|
| `text` (Voreinstellung) | Textfeld, mit `multiline="yes"` mehrzeilig | der eingegebene Text |
| `checkbox` | Ankreuzfeld | `value` (Voreinstellung `Yes`) oder `Off` |
| `radio` | Radiobutton; Knöpfe mit demselben Namen bilden eine Gruppe | `value` des ausgewählten Knopfs oder `Off` |
| `choice` | Combobox, mit `editable="yes"` mit freier Eingabe, mit `list="yes"` Listenfeld | `value` des ausgewählten Eintrags |

Die Einträge eines Auswahlfelds stehen in [`<Option>`]({{< relref "/reference/commands/option" >}}), gerne aus den Daten:

```xml
<Formfield type="choice" name="land" value="{@land}">
  <ForAll select="land">
    <Option value="{@code}"><Value select="."/></Option>
  </ForAll>
</Formfield>
```

Weitere Eigenschaften: `readonly="yes"` (nicht änderbar), `required="yes"` (Pflichtfeld), `maxlength` (höchste Zeichenzahl bei Textfeldern), `checked="yes"` (Checkbox angekreuzt, Radiobutton ausgewählt) und `tooltip` (Kurzbeschreibung, die Viewer beim Überfahren mit der Maus zeigen und Screenreader vorlesen).

## Feldnamen

Der Name ist Pflicht. Punkte im Namen bilden eine Hierarchie: `bestellung.artikel.4711.menge` ergibt im PDF die Knoten `bestellung`, `artikel` und `4711` mit dem Feld `menge`. Die Auswertewerkzeuge liefern die voll qualifizierten Namen. Namen werden wie alle Attribute mit XPath in geschweiften Klammern gebildet:

```xml
<Formfield name="{concat('bestellung.artikel.', @nr, '.menge')}"/>
```

Ein Name darf nur einmal vorkommen. Ein zweites Feld mit demselben Namen ist ein Fehler, und das zweite Feld entfällt. Ausnahmen:

* **Radiobuttons** mit demselben Namen bilden eine Gruppe.
* **`shared="yes"`**: Das Feld erscheint mehrmals und zeigt überall denselben Wert, etwa eine Kundennummer auf jeder Seite oder ein Feld in einem wiederholten Tabellenkopf.

Ein Name darf nicht zugleich Feld und Anfang eines anderen Namens sein (`a.b` und `a.b.c`).

## Platzierung und Größe

Ein Feld kann an drei Stellen stehen:

* **Im Absatz**, wie ein Wort im Text. Die Grundlinie des Feldtexts liegt auf der Grundlinie des Absatzes. Ist das Feld höher als der Zeilenabstand, wird die Zeile höher.
* **In `<PlaceObject>`**, mit `width` und `height` in Rasterzellen oder als Längen.
* **Direkt in `<Td>`.** Ein Text- oder Auswahlfeld ohne `width` füllt die Breite der Zelle aus, ohne `height` ihre Höhe. Für die Spaltenbreite zählt das Feld mit `minwidth` (Voreinstellung: doppelte Schriftgröße); feste Breiten gibt man wie gewohnt in `<Columns>` an. Checkboxen und Radiobuttons füllen nicht, sie folgen `align` und `valign` der Zelle.

Ohne Angaben ist ein Textfeld zehnmal so breit und anderthalbmal so hoch wie die Schriftgröße, ein mehrzeiliges Textfeld drei Zeilen hoch, ein Listenfeld so hoch wie bis zu fünf Einträge und eine Checkbox oder ein Radiobutton so groß wie die Schriftgröße. Felder, die kaum höher als die Schrift sind, setzen manche Viewer beim Bearbeiten zu tief; anderthalbfache Schriftgröße ist ein gutes Mindestmaß.

Beschriftung und Feld im selben Absatz stehen auf derselben Grundlinie. In getrennten Tabellenzellen gilt das nicht genau, weil das Feld seinen Text mit den Maßen der Schrift senkrecht zentriert, der Absatz dagegen mit seinem Zeilenabstand. Für saubere Linien setzt man Beschriftung und Feld in einen Absatz und richtet die Felder mit einem Tabstopp aus.

## Aussehen

Ohne weitere Angaben hat ein Feld weder Rahmen noch Hintergrund; Viewer heben Felder meist selbst farbig hervor. Rahmen, Hintergrund und Textfarbe kommen aus CSS (Element `formfield`) oder aus den Attributen `background-color`, `border-width`, `border-color`, `border-style` und `color`:

```xml
<Stylesheet>
  formfield { background-color: #eef3fb; border-bottom: 0.5pt solid #7a8ca8 }
  td formfield { border: none }
  formfield.wichtig { border: 1pt solid red }
</Stylesheet>
```

Die Seiten des Rahmens lassen sich einzeln setzen; gezeichnet werden `solid`, `dashed` und `dotted`. Radiobuttons sind rund, Checkboxen bekommen ein Kreuz, beides in der Textfarbe.

Rahmen und Hintergrund von Text- und Auswahlfeldern sind nur am Bildschirm sichtbar. Beim Drucken fallen sie weg, gedruckt wird nur der eingetragene Text: Das ausgefüllte Formular sieht auf Papier aus wie ein Papierformular, in das jemand geschrieben hat. Technisch liegen Rahmen und Hintergrund dafür in einer eigenen Annotation unter dem Feld. Sie ist als nicht druckbar markiert und gehört zusätzlich zu einer optionalen Inhaltsebene, die beim Drucken ausgeschaltet ist, denn nicht jeder Viewer beachtet beides. Checkboxen und Radiobuttons behalten ihren Rahmen auch im Druck. PDF/A und PDF/UA erlauben weder nicht druckbare Annotationen noch das Umschalten der Ebene beim Drucken; dort werden Rahmen und Hintergrund mitgedruckt.

Das Aussehen beim Öffnen setzt der Publisher selbst, mit der Schrift des umgebenden Texts (oder der in `fontfamily` angegebenen) und mit allen Satzfunktionen. Beim Bearbeiten zeichnet der Viewer das Feld neu. Dafür braucht er eine Schrift im PDF, die alle Zeichen enthält, die jemand eintippen könnte:

* Ohne `fontfamily` bearbeitet der Viewer mit Helvetica. Die ist nicht eingebettet und deckt nur westeuropäische Zeichen sicher ab.
* Mit `fontfamily` bettet der Publisher die normale Schrift der Familie zusätzlich vollständig ein. Die Datei wird um die Größe der Schriftdatei größer.

Wie gut die Viewer diese Schrift nutzen, ist unterschiedlich (siehe unten). Zeichnet ein Viewer ein Feld beim Bearbeiten neu, übernimmt er Rahmen und Hintergrund nur in einfacher Form: eine Rahmenfarbe und -breite für alle Seiten, eine Hintergrundfarbe. Das betrifft Checkboxen und Radiobuttons sowie alle Felder in PDF/A und PDF/UA; bei den übrigen Feldern bleiben Rahmen und Hintergrund erhalten, weil sie nicht zum Feld selbst gehören.

## Formulardaten auslesen

Ein ausgefülltes Formular enthält die Werte unter den Feldnamen. Zum Auslesen eignen sich:

* `pdfcpu form export formular.pdf formular.json` schreibt alle Felder als JSON, nach Feldart gruppiert (`textfield`, `checkbox`, `radiobuttongroup`, `combobox`, `listbox`).
* `pdftk formular.pdf dump_data_fields_utf8` gibt je Feld Name, Art und Wert als Text aus.
* `qpdf --json --json-key=acroform formular.pdf` liefert die Felder mit vollem Namen und Wert als JSON.

Das Rezept [Bestellformular aus den Daten]({{< relref "/howto/orderform" >}}) zeigt, wie man mit `jq` aus dem JSON die Bestellpositionen gewinnt.

Auch ein Wert, der als normaler Text gedruckt wird, etwa eine Rechnungsnummer, lässt sich auslesen: Neben dem Text trägt ein verstecktes Feld denselben Wert. Ein Feld mit `hidden="yes"` wird weder angezeigt noch gedruckt und nimmt keinen Platz ein; der Text sieht in jedem Viewer aus wie bisher.

```xml
<Paragraph>
  <Value>Rechnung </Value>
  <Value select="@rechnung"/>
  <Formfield name="rechnung" value="{@rechnung}" readonly="yes" hidden="yes"/>
</Paragraph>
```

## PDF/UA, PDF/A und PDF/X

* **PDF/UA** ([Barrierefreiheit]({{< relref "accessibility" >}})): Jedes Feld wird zu einem Strukturelement `Form` im umgebenden Absatz oder in der Tabellenzelle; die Tab-Reihenfolge folgt der Struktur. Jedes Feld braucht einen `tooltip`, sonst gibt es einen Fehler. Versteckte Felder gehören nicht zur Struktur und brauchen keinen Tooltip.
* **PDF/A-3**: Text- und Auswahlfelder brauchen `fontfamily`, damit die Schrift zum Bearbeiten eingebettet ist; sonst gibt es einen Fehler. PDF/A erlaubt keine versteckten Felder; ein Feld mit `hidden="yes"` bekommt stattdessen ein leeres Rechteck und ist so ebenfalls unsichtbar. Wie im übrigen Dokument müssen die Farben zur Ausgabebedingung passen: RGB-Farben wie `#eef3fb` brauchen ein RGB-Farbprofil.
* **PDF/X** kennt keine Formularfelder. Der Publisher gibt dann nur das Aussehen der Felder als normalen Seiteninhalt aus und warnt einmal.

## Verhalten der PDF-Viewer

Formulare werden in sehr unterschiedlichen Programmen ausgefüllt. Stand der Tests (Dezember 2026):

| Viewer | Ausfüllen und Speichern | Besonderheiten |
|---|---|---|
| Adobe Acrobat und Reader | zuverlässig | verwendet die Bearbeitungsschrift für alle Zeichen |
| Firefox (pdf.js) | zuverlässig | beim Tippen erscheint ein Eingabefeld des Browsers; gespeichert wird mit der Bearbeitungsschrift |
| Chrome, Edge (PDFium) | zuverlässig | zeigt keine Tooltips; die Bearbeitungsschrift nur für westeuropäische Zeichen, sonst Systemschriften |
| Vorschau (macOS) | mit Einschränkungen | ignoriert die Bearbeitungsschrift; bei Feldern, die mehr als einmal vorkommen und einen Punkt im Namen haben (Radiobuttons, `shared`), landet der Wert nicht am Feld; schreibt die Datei formal fehlerhaft; zeichnet Textfelder selbst, der Text sitzt dabei etwas tiefer |
| Dateien-App (iOS) | ja | verwirft beim Sichern die Bearbeitungsschrift; Checkboxen reagieren erst außerhalb des Ausfüllmodus auf Tippen |
| Skim (macOS) | nein | speichert keine Formularwerte; zeichnet Textfelder wie die Vorschau etwas tiefer |

Dateien, die mit der Vorschau gespeichert wurden, repariert `qpdf datei.pdf repariert.pdf` vor dem Auslesen; danach liest `pdftk` sie richtig.

## Testen

`<Trace dump-formfields="yes"/>` schreibt die Felder mit Name, Art, Wert, Eigenschaften und Größe in die Datei `<jobname>-formfields.xml`. Die Qualitätssicherung (`sp compare`) vergleicht sie mit einer Datei `reference-formfields.xml` im Testverzeichnis, wenn es eine gibt.

## Was nicht geht

* JavaScript im Formular: Berechnungen, Prüfungen und Zahlenformate bei der Eingabe.
* Schaltflächen zum Absenden oder Zurücksetzen des Formulars.
* Signaturfelder und die Mehrfachauswahl in Listenfeldern.
* Formularfelder aus HTML (`<input>`, `<select>`).
