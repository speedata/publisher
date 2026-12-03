---
title: "Bestellformular aus den Daten"
weight: 50
type: docs
---

## Aufgabe

Confixa schickt Stammkunden ein Bestellformular als PDF. Die Kundendaten sind schon eingetragen, für jeden Artikel gibt es ein Feld für die Menge, dazu Versandart, eine Bemerkung und die Bestätigung der Geschäftsbedingungen. Der Kunde füllt das PDF in einem gewöhnlichen PDF-Viewer aus, speichert es und schickt es zurück. Confixa liest die Bestellung danach maschinell aus und übernimmt sie in die Auftragsbearbeitung.

![Bestellformular mit vorbelegten Kundendaten, einer Artikeltabelle mit Mengenfeldern, Radiobuttons für die Versandart, einem Bemerkungsfeld und einer Checkbox für die Geschäftsbedingungen](/img/howto-orderform.png)

## Entscheidung

Ein ausfüllbares Formular lässt sich auch in Acrobat oder InDesign von Hand bauen. Der Publisher lohnt sich, sobald eine der folgenden Fragen mit Ja beantwortet wird:

* **Kommen die Inhalte aus Daten?** Jeder Kunde bekommt seine eigenen Vorbelegungen, das Sortiment ändert sich, die Zahl der Artikelzeilen schwankt.
* **Soll der Rücklauf automatisch ausgewertet werden?** Dann brauchen die Felder Namen, die sich den Datensätzen wieder zuordnen lassen, etwa die Artikelnummer im Feldnamen.
* **Werden viele Formulare erzeugt?** Ein Formular je Kunde, je Filiale oder je Monat entsteht im selben Lauf wie jedes andere Dokument.

Für die Platzierung der Felder gibt es drei Orte, die sich mischen lassen:

| Ort | Geeignet für |
|---|---|
| Im Absatz, wie ein Wort im Text | Beschriftung und Feld in einer Zeile, Ankreuzfelder vor einem Satz |
| Direkt in einer Tabellenzelle | Eine Zeile je Artikel; das Feld füllt die Zelle aus |
| Mit `<PlaceObject>` frei auf der Seite | Größere Felder wie ein mehrzeiliges Bemerkungsfeld |

## Lösung

### Die Daten

Zu den Artikeldaten kommen ein Element `customer` mit den Kundendaten und die Liste der Lieferländer:

```xml
<data company="Confixa">
  <customer number="K-10482" name="Schreinerei Holzmann" contact="Anna Holzmann"
            country="DE"/>
  <country code="DE">Deutschland</country>
  <country code="AT">Österreich</country>
  <country code="CH">Schweiz</country>
  <group name="Spanplattenschrauben" code="CS">
    <article number="CS-3516" dim="3,5 × 16" pu="1000" price="5,40"/>
    <article number="CS-3520" dim="3,5 × 20" pu="1000" price="5,80"/>
    <article number="CS-4030" dim="4,0 × 30" pu="500" price="4,90"/>
    <article number="CS-4040" dim="4,0 × 40" pu="500" price="5,80"/>
    <article number="CS-5050" dim="5,0 × 50" pu="200" price="4,70"/>
  </group>
  <group name="Nylondübel" code="ND">
    <article number="ND-0630" dim="6 × 30" pu="100" price="2,90"/>
    <article number="ND-0840" dim="8 × 40" pu="100" price="3,80"/>
    <article number="ND-1050" dim="10 × 50" pu="50" price="3,40"/>
  </group>
</data>
```

### Schritt 1: Felder im Text, vorbelegt aus den Daten

Ein Feld entsteht mit [`<Formfield>`]({{< relref "/reference/commands/formfield" >}}). Pflicht ist nur der Name, unter dem der Wert später ausgelesen wird. Der Startwert kommt aus `value`, das wie alle Attribute XPath-Ausdrücke in geschweiften Klammern auswertet:

```xml
<Paragraph textformat="form">
  <Value>Firma&#9;</Value>
  <Formfield name="customer.name" value="{@name}" width="8cm" tooltip="Firma"/>
</Paragraph>
```

Das Feld steht im Absatz wie ein Wort, seine Grundlinie liegt auf der Grundlinie des Textes. Ein Tabstopp im Textformat (`tab-stops="4cm"`) richtet die Felder untereinander aus. Die Kundennummer bekommt `readonly="yes"`, sie lässt sich im Viewer nicht ändern. Der `tooltip` erscheint, wenn die Maus über dem Feld steht, und wird von Screenreadern vorgelesen.

Das Lieferland ist ein Auswahlfeld (`type="choice"`). Seine Einträge kommen mit [`<Option>`]({{< relref "/reference/commands/option" >}}) aus den Daten; `value` wählt den Eintrag mit diesem Wert aus:

```xml
<Formfield type="choice" name="customer.country" value="{@country}" width="4cm">
  <ForAll select="../country">
    <Option value="{@code}"><Value select="."/></Option>
  </ForAll>
</Formfield>
```

Im Formular steht »Deutschland«, im Rücklauf der Code `DE`.

### Schritt 2: Ein Mengenfeld je Artikel

In der Tabelle steht das Feld direkt in der Zelle. Ohne `width` und `height` füllt es die Zelle aus, die Breite bestimmt also die Spaltendefinition. Der Name enthält die Artikelnummer:

```xml
<Td border-bottom="0.25pt">
  <Formfield name="{concat('order.', @number, '.quantity')}"
             maxlength="5" tooltip="{concat('Menge ', @number)}"/>
</Td>
```

Punkte im Namen bauen eine Hierarchie: Alle Mengen liegen unter `order`, darunter je Artikel ein Knoten. Die Auswertewerkzeuge liefern die voll qualifizierten Namen wie `order.CS-3520.quantity`, aus denen sich die Artikelnummer wieder herauslösen lässt. Jeder Name darf nur einmal vorkommen; ein Feld, das bewusst mehrfach erscheint (zum Beispiel in einem wiederholten Tabellenkopf), braucht `shared="yes"`.

### Schritt 3: Versandart, Bemerkung und Bestätigung

Radiobuttons mit demselben Namen bilden eine Gruppe, von der nur einer ausgewählt sein kann. Jeder Knopf braucht seinen eigenen Wert:

```xml
<Formfield type="radio" name="shipping" value="standard" checked="yes" tooltip="Standardversand"/>
<Value> Standard </Value>
<Formfield type="radio" name="shipping" value="express" tooltip="Expressversand"/>
<Value> Express</Value>
```

Das Bemerkungsfeld ist ein mehrzeiliges Textfeld (`multiline="yes"`), das mit `<PlaceObject>` eine Breite und Höhe in Rasterzellen bekommt. Die Checkbox für die Geschäftsbedingungen ist mit `required="yes"` als Pflichtfeld markiert. Viewer heben Pflichtfelder hervor, prüfen sie aber nicht alle beim Speichern.

### Schritt 4: Das Aussehen

Ohne weitere Angaben haben Felder weder Rahmen noch Hintergrund. Das Aussehen kommt aus CSS, wie bei den anderen Befehlen auch:

```xml
<Stylesheet>
  formfield { background-color: #eef3fb; border-bottom: 0.5pt solid #7a8ca8 }
  formfield.box { border: 0.5pt solid #7a8ca8 }
</Stylesheet>
```

Die Klasse `box` bekommen das Bemerkungsfeld, die Radiobuttons und die Checkbox. Radiobuttons zeichnet der Publisher rund. Rahmen und Hintergrund der Text- und Auswahlfelder erscheinen nur am Bildschirm; druckt der Kunde das ausgefüllte Formular aus, stehen dort nur seine Eintragungen, wie auf einem Papierformular.

### Schritt 5: Den Rücklauf auswerten

Zum Auslesen eignen sich [pdfcpu](https://pdfcpu.io) und [pdftk](https://www.pdflabs.com/tools/pdftk-the-pdf-toolkit/). pdfcpu schreibt alle Felder als JSON:

```shell
pdfcpu form export bestellung.pdf bestellung.json
```

Mit [jq](https://jqlang.org) werden daraus die Bestellpositionen, also alle ausgefüllten Mengenfelder mit der Artikelnummer:

```shell
jq -r '.forms[0].textfield[]
       | select(.name | startswith("order.")) | select(.value != "")
       | "\(.name | split(".")[1]) \(.value)"' bestellung.json
```

```
ND-0840 10
CS-3520 4
```

Radiobuttons stehen unter `radiobuttongroup` (hier `shipping` mit dem Wert `express`), Checkboxen unter `checkbox` (`terms` mit `true`), Auswahlfelder unter `combobox` (`customer.country` mit `DE`). Wer lieber Text verarbeitet, nimmt `pdftk bestellung.pdf dump_data_fields_utf8`, das je Feld Name und Wert ausgibt.

### Vollständiges Beispiel

Das lauffähige Projekt gibt es auch im [Beispiel-Repository](https://github.com/speedata/examples/tree/master/manual/orderform), dort mit englischen Texten.

```xml
<Layout xmlns="urn:speedata.de:2009/publisher/en"
  xmlns:sd="urn:speedata:2009/publisher/functions/en">

  <Pageformat width="210mm" height="297mm"/>
  <SetGrid width="5mm" height="12pt"/>
  <Pagetype name="page" test="true()">
    <Margin left="20mm" right="20mm" top="20mm" bottom="20mm"/>
  </Pagetype>

  <DefineFontfamily name="title" fontsize="16" leading="20">
    <Regular fontface="TeXGyreHeros-Bold"/>
  </DefineFontfamily>

  <!-- Beschriftung links, Feld am Tabstopp -->
  <DefineTextformat name="form" alignment="leftaligned" tab-stops="4cm"
                    margin-bottom="4pt"/>

  <Stylesheet>
    formfield { background-color: #eef3fb; border-bottom: 0.5pt solid #7a8ca8 }
    formfield.box { border: 0.5pt solid #7a8ca8 }
  </Stylesheet>

  <Record element="data">
    <PlaceObject>
      <Textblock>
        <Paragraph fontfamily="title"><Value>Bestellung bei Confixa</Value></Paragraph>
      </Textblock>
    </PlaceObject>

    <!-- Kundendaten, aus den Daten vorausgefüllt -->
    <PlaceObject column="1" row="4">
      <Textblock width="34">
        <ForAll select="customer">
          <Paragraph textformat="form">
            <Value>Kundennummer&#9;</Value>
            <Formfield name="customer.number" value="{@number}" width="3cm"
                       readonly="yes" tooltip="Kundennummer"/>
          </Paragraph>
          <Paragraph textformat="form">
            <Value>Firma&#9;</Value>
            <Formfield name="customer.name" value="{@name}" width="8cm" tooltip="Firma"/>
          </Paragraph>
          <Paragraph textformat="form">
            <Value>Ansprechpartner&#9;</Value>
            <Formfield name="customer.contact" value="{@contact}" width="8cm"
                       tooltip="Ansprechpartner"/>
          </Paragraph>
          <Paragraph textformat="form">
            <Value>Lieferland&#9;</Value>
            <Formfield type="choice" name="customer.country" value="{@country}"
                       width="4cm" tooltip="Lieferland">
              <ForAll select="../country">
                <Option value="{@code}"><Value select="."/></Option>
              </ForAll>
            </Formfield>
          </Paragraph>
        </ForAll>
      </Textblock>
    </PlaceObject>
    <NextRow rows="2"/>

    <!-- Artikel mit Mengenfeld -->
    <PlaceObject column="1">
      <Table stretch="max" padding="3pt">
        <Columns>
          <Column width="3cm"/>
          <Column width="1*"/>
          <Column width="2cm" align="right"/>
          <Column width="2.5cm" align="right"/>
          <Column width="2.5cm"/>
        </Columns>
        <Tablehead>
          <Tr background-color="lightgray">
            <Td><Paragraph><B><Value>Art.-Nr.</Value></B></Paragraph></Td>
            <Td><Paragraph><B><Value>Abmessung</Value></B></Paragraph></Td>
            <Td><Paragraph><B><Value>VE</Value></B></Paragraph></Td>
            <Td><Paragraph><B><Value>Preis in €</Value></B></Paragraph></Td>
            <Td><Paragraph><B><Value>Menge (VE)</Value></B></Paragraph></Td>
          </Tr>
        </Tablehead>
        <ForAll select="group">
          <Tr top-distance="6pt">
            <Td colspan="5" border-bottom="1pt">
              <Paragraph><B><Value select="@name"/></B></Paragraph>
            </Td>
          </Tr>
          <ForAll select="article">
            <Tr valign="middle">
              <Td border-bottom="0.25pt"><Paragraph><Value select="@number"/></Paragraph></Td>
              <Td border-bottom="0.25pt"><Paragraph><Value select="@dim"/></Paragraph></Td>
              <Td border-bottom="0.25pt"><Paragraph><Value select="@pu"/></Paragraph></Td>
              <Td border-bottom="0.25pt"><Paragraph><Value select="@price"/></Paragraph></Td>
              <Td border-bottom="0.25pt">
                <Formfield name="{concat('order.', @number, '.quantity')}"
                           maxlength="5" tooltip="{concat('Menge ', @number)}"/>
              </Td>
            </Tr>
          </ForAll>
        </ForAll>
      </Table>
    </PlaceObject>

    <!-- Versand, Bemerkung, AGB -->
    <NextRow rows="1"/>
    <PlaceObject column="1">
      <Textblock width="34">
        <Paragraph>
          <Value>Versand: </Value>
          <Formfield type="radio" class="box" name="shipping" value="standard"
                     checked="yes" tooltip="Standardversand"/>
          <Value> Standard   </Value>
          <Formfield type="radio" class="box" name="shipping" value="express"
                     tooltip="Expressversand"/>
          <Value> Express</Value>
        </Paragraph>
        <Paragraph><Value>Bemerkung:</Value></Paragraph>
      </Textblock>
    </PlaceObject>
    <PlaceObject column="1">
      <Formfield name="remark" class="box" multiline="yes" width="34" height="4"
                 tooltip="Bemerkung"/>
    </PlaceObject>
    <PlaceObject column="1">
      <Textblock width="34">
        <Paragraph>
          <Formfield type="checkbox" class="box" name="terms" required="yes"
                     tooltip="AGB gelesen"/>
          <Value> Ich habe die Allgemeinen Geschäftsbedingungen gelesen.</Value>
        </Paragraph>
      </Textblock>
    </PlaceObject>
  </Record>
</Layout>
```

## Grenzen

* **Kein Rechnen im Formular:** Summen, Prüfungen von Eingaben oder Zahlenformate brauchen JavaScript im PDF, das der Publisher nicht erzeugt. Die Auswertung rechnet beim Rücklauf.
* **Kein Absenden aus dem PDF:** Schaltflächen, die das Formular per Web-Anfrage verschicken, unterstützt der Publisher nicht; sie funktionieren auch in Browsern und in der Vorschau von macOS kaum. Der Kunde speichert das PDF und schickt es zurück.
* **Viewer verhalten sich unterschiedlich:** Acrobat, Firefox und Chrome speichern die Werte zuverlässig. Die Vorschau von macOS schreibt bei Feldern mit Punkten im Namen, die mehr als einmal vorkommen (Radiobuttons, `shared`), den Wert nicht ans Feld. Vor dem Auslesen einer Datei aus der Vorschau hilft `qpdf datei.pdf repariert.pdf`. Einzelheiten stehen im Handbuch unter [Formulare]({{< relref "forms" >}}).
* **Schrift beim Bearbeiten:** Das Startaussehen setzt der Publisher mit der Schrift des Dokuments. Beim Tippen zeichnet der Viewer das Feld neu, ohne `fontfamily` mit Helvetica. Mit `fontfamily` wird die Schrift dafür vollständig eingebettet, was die Datei um die Größe der Schriftdatei wachsen lässt.
