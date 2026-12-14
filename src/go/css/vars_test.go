package css

import (
	"strings"
	"testing"
)

func TestResolveValue(t *testing.T) {
	vars := map[string]string{
		"--a":     "4pt",
		"--color": "rgb(1,2,3)",
		"--Case":  "upper",
		"--empty": "",
	}
	tests := []struct {
		in, out string
		err     bool
	}{
		{"var(--a)", "4pt", false},
		{"var(--a) 0", "4pt 0", false},
		{"1pt solid var(--color)", "1pt solid rgb(1,2,3)", false},
		{"VAR( --a )", "4pt", false},
		{"var(--a)var(--a)", "4pt4pt", false},
		{"var(--case)", "", true},
		{"var(--Case)", "upper", false},
		{"var(--x)", "", true},
		{"var(--x, 2pt)", "2pt", false},
		{"var(--x,)", "", false},
		{"var(--x, var(--y, red))", "red", false},
		{"var(--x, var(--a))", "4pt", false},
		{"var(--x, rgb(1, 2, 3))", "rgb(1, 2, 3)", false},
		{"var(--x, \"a)b\")", "\"a)b\"", false},
		{"var(--a, ignored)", "4pt", false},
		{"var(--x, var(--y))", "", true},
		{"a var(--empty) b", "a  b", false},
		{"novar(--a)", "novar(--a)", false},
		{"var(a)", "", true},
		{"var(--a", "", true},
		{"no reference", "no reference", false},
	}
	for _, tc := range tests {
		got, err := resolveValue(tc.in, vars)
		if tc.err {
			if err == nil {
				t.Errorf("resolveValue(%q) = %q, want error", tc.in, got)
			}
			continue
		}
		if err != nil {
			t.Errorf("resolveValue(%q): unexpected error %v", tc.in, err)
			continue
		}
		if got != tc.out {
			t.Errorf("resolveValue(%q) = %q, want %q", tc.in, got, tc.out)
		}
	}
}

func TestComputeVars(t *testing.T) {
	inherited := map[string]string{"--a": "1pt", "--b": "blue"}

	vars, errs := computeVars(inherited, nil)
	if len(errs) != 0 || vars["--a"] != "1pt" {
		t.Errorf("no declarations: got %v, %v", vars, errs)
	}

	vars, errs = computeVars(inherited, []varDecl{
		{"--a", "2pt"},
		{"--c", "var(--a) var(--b)"},
		{"--d", "var(--e)"},
		{"--e", "var(--a)"},
		{"--a", "3pt"},
	})
	if len(errs) != 0 {
		t.Errorf("unexpected errors %v", errs)
	}
	want := map[string]string{"--a": "3pt", "--b": "blue", "--c": "3pt blue", "--d": "3pt", "--e": "3pt"}
	for k, v := range want {
		if vars[k] != v {
			t.Errorf("%s = %q, want %q", k, vars[k], v)
		}
	}
	if inherited["--a"] != "1pt" || len(inherited) != 2 {
		t.Errorf("inherited map changed: %v", inherited)
	}

	// undefined: the declaration is dropped, the earlier one applies
	vars, errs = computeVars(inherited, []varDecl{
		{"--b", "red"},
		{"--b", "var(--undefined)"},
		{"--c", "var(--undefined)"},
	})
	if vars["--b"] != "red" {
		t.Errorf("--b = %q, want red", vars["--b"])
	}
	if _, ok := vars["--c"]; ok {
		t.Errorf("--c should be undefined, got %q", vars["--c"])
	}
	if len(errs) != 2 {
		t.Errorf("want 2 errors, got %v", errs)
	}

	// a cycle invalidates all of its declarations, even with a fallback;
	// the inherited value applies
	vars, errs = computeVars(inherited, []varDecl{
		{"--a", "var(--x, 5pt)"},
		{"--x", "var(--a, 6pt)"},
		{"--self", "var(--self, 1pt)"},
		{"--ok", "var(--a)"},
	})
	if vars["--a"] != "1pt" {
		t.Errorf("--a = %q, want inherited 1pt", vars["--a"])
	}
	if _, ok := vars["--x"]; ok {
		t.Errorf("--x should be undefined, got %q", vars["--x"])
	}
	if _, ok := vars["--self"]; ok {
		t.Errorf("--self should be undefined, got %q", vars["--self"])
	}
	if vars["--ok"] != "1pt" {
		t.Errorf("--ok = %q, want 1pt", vars["--ok"])
	}
	if len(errs) < 3 {
		t.Errorf("want at least 3 errors, got %v", errs)
	}
}

// htmlStyles parses an HTML fragment and returns the computed styles of the
// elements with an id attribute.
func htmlStyles(t *testing.T, htmltext, csstext string, initial map[string]string) map[string]map[string]string {
	t.Helper()
	c := NewCSSParser()
	c.InitialVars = initial
	r, err := c.ParseHTMLFragment(htmltext, csstext)
	if err != nil {
		t.Fatal(err)
	}
	ret := map[string]map[string]string{}
	for n, st := range r.Styles {
		for _, a := range n.Attr {
			if a.Key == "id" {
				ret[a.Val] = st
			}
		}
	}
	return ret
}

func TestHTMLVars(t *testing.T) {
	css := `
:root { --main: rgb(1,2,3); --gap: 4pt }
div { --gap: 6pt; --text: "»" }
.a { color: var(--main); padding: var(--gap) 0 }
.b { color: green; color: var(--undefined) }
.c { color: var(--undefined, blue) }
.d::before { --text: "«"; content: var(--text) }
.e::before { content: var(--text) }
.f { color: var(--fromlayout) }
.g { border: 1pt solid var(--main) }
`
	html := `<body>
<p id="a" class="a">a</p>
<div id="div"><p id="a2" class="a">a</p><p id="d" class="d">d</p><p id="e" class="e">e</p></div>
<p id="b" class="b">b</p>
<p id="c" class="c">c</p>
<p id="f" class="f">f</p>
<p id="g" class="g">g</p>
<p id="h" style="--main: red; color: var(--main)">h</p>
</body>`
	st := htmlStyles(t, html, css, map[string]string{"--fromlayout": "yellow"})
	checks := []struct{ id, prop, want string }{
		{"a", "color", "rgb( 1 , 2 , 3 )"}, // as stringValue serializes it,
		{"a", "padding-top", "4pt"},
		{"a", "padding-left", "0"},
		{"a2", "padding-top", "6pt"},
		{"b", "color", "green"},
		{"c", "color", "blue"},
		{"d", "before::content", "«"},
		{"e", "before::content", "»"},
		{"f", "color", "yellow"},
		{"g", "border-top-color", "rgb( 1 , 2 , 3 )"},
		{"g", "border-top-width", "1pt"},
		{"h", "color", "red"},
	}
	for _, c := range checks {
		if got := st[c.id][c.prop]; got != c.want {
			t.Errorf("#%s %s = %q, want %q", c.id, c.prop, got, c.want)
		}
	}
	for id, s := range st {
		for k := range s {
			if isCustomProperty(k) || strings.HasPrefix(k, "-") {
				t.Errorf("#%s: custom property %q in the computed styles", id, k)
			}
		}
	}
}

func TestHTMLVarsInitialWin(t *testing.T) {
	css := `:root { --main: black; --derived: var(--main) } html { --own: blue } p { color: var(--main); background-color: var(--own) } p.d { color: var(--derived) }`
	html := `<body><p id="p">x</p><p id="d" class="d">y</p></body>`
	st := htmlStyles(t, html, css, map[string]string{"--main": "red", "--derived": "black"})
	checks := []struct{ id, prop, want string }{
		{"p", "color", "red"},
		{"p", "background-color", "blue"},
		{"d", "color", "black"},
	}
	for _, c := range checks {
		if got := st[c.id][c.prop]; got != c.want {
			t.Errorf("#%s %s = %q, want %q", c.id, c.prop, got, c.want)
		}
	}
}

func TestHTMLStyleAttributeWins(t *testing.T) {
	css := `p { color: blue; margin-top: 3pt } p.c { color: green }`
	html := `<body><p id="a" style="color: red">a</p><p id="b" class="c" style="color: red; margin-top: 1pt">b</p><p id="c" class="c">c</p></body>`
	st := htmlStyles(t, html, css, nil)
	checks := []struct{ id, prop, want string }{
		{"a", "color", "red"},
		{"a", "margin-top", "3pt"},
		{"b", "color", "red"},
		{"b", "margin-top", "1pt"},
		{"c", "color", "green"},
	}
	for _, c := range checks {
		if got := st[c.id][c.prop]; got != c.want {
			t.Errorf("#%s %s = %q, want %q", c.id, c.prop, got, c.want)
		}
	}
}

func TestHTMLImportant(t *testing.T) {
	css := `.bold { font-weight: bold !important } p.x { font-weight: normal }
.it { font-style: italic ! important } .u { text-decoration: underline !important }
.red { color: red !important } p { --c: blue !important } .v { color: var(--c) }`
	html := `<body><p id="a" class="bold x">a</p><p id="b" class="it">b</p><p id="c" class="u">c</p>
<p id="d" class="red" style="color: green">d</p><p id="e" class="red" style="color: green !important">e</p><p id="f" class="v">f</p></body>`
	st := htmlStyles(t, html, css, nil)
	checks := []struct{ id, prop, want string }{
		{"a", "font-weight", "bold"},
		{"b", "font-style", "italic"},
		{"c", "text-decoration-line", "underline"},
		{"d", "color", "red"},
		{"e", "color", "green"},
		{"f", "color", "blue"},
	}
	for _, c := range checks {
		if got := st[c.id][c.prop]; got != c.want {
			t.Errorf("#%s %s = %q, want %q", c.id, c.prop, got, c.want)
		}
	}
}

func TestContentAltText(t *testing.T) {
	css := `
.a::before { content: "A" / "alt" }
.b::before { content: "B"/"" }
.c::before { --fa: "C"; content: var(--fa)/"" }
.d::before { content: "D" }
:is(.e, .f)::before { content: "E" }
`
	html := `<body><p id="a" class="a">a</p><p id="b" class="b">b</p><p id="c" class="c">c</p><p id="d" class="d">d</p><p id="f" class="f">f</p></body>`
	st := htmlStyles(t, html, css, nil)
	for id, want := range map[string]string{"a": "A", "b": "B", "c": "C", "d": "D", "f": "E"} {
		if got := st[id]["before::content"]; got != want {
			t.Errorf("#%s before::content = %q, want %q", id, got, want)
		}
	}
}

func TestHTMLCalc(t *testing.T) {
	css := `
:root { --s: 0.5; --w: 2em }
.a { font-size: calc(14 / 16 * 1em) }
.b { vertical-align: calc((6 / 14 - 0.375) * 1em) }
.c { margin-left: calc(1em - 5pt) }
.d { margin-left: calc(-1 * var(--w, 2em)) }
.e { font-size: calc(var(--s) * 1em) }
.f { width: calc(100% - -2pt) }
.g { margin: calc(1em + 2pt) 0 }
.h { margin-left: -5pt; margin-right: -10% }
`
	html := `<body>
<p id="a" class="a">a</p>
<p id="b" class="b">b</p>
<p id="c" class="c">c</p>
<p id="d" class="d">d</p>
<p id="e" class="e">e</p>
<p id="f" class="f">f</p>
<p id="g" class="g">g</p>
<p id="h" class="h">h</p>
</body>`
	st := htmlStyles(t, html, css, nil)
	checks := []struct{ id, prop, want string }{
		{"a", "font-size", "calc( 14 / 16 * 1em )"},
		{"b", "vertical-align", "calc( ( 6 / 14 - 0.375 ) * 1em )"},
		{"c", "margin-left", "calc( 1em - 5pt )"},
		{"d", "margin-left", "calc( -1 * 2em )"},
		{"e", "font-size", "calc( 0.5 * 1em )"},
		{"f", "width", "calc( 100% - -2pt )"},
		{"g", "margin-top", "calc( 1em + 2pt )"},
		{"g", "margin-left", "0"},
		{"h", "margin-left", "-5pt"},
		{"h", "margin-right", "-10%"},
	}
	for _, c := range checks {
		if got := st[c.id][c.prop]; got != c.want {
			t.Errorf("#%s %s = %q, want %q", c.id, c.prop, got, c.want)
		}
	}
}

func TestHTMLDefaultsLose(t *testing.T) {
	// The built-in defaults are a separate origin: every rule of the
	// document wins over them, even with a lower specificity (#766).
	css := `html { font-size: 20pt; font-family: serif } ul { margin-top: 3pt } h2 { margin: 0 }`
	html := `<body><ul id="outer"><li><ul id="inner"><li>x</li></ul></li></ul><h2 id="h">h</h2><p id="p">p</p></body>`
	c := NewCSSParser()
	r, err := c.ParseHTMLFragment(html, css)
	if err != nil {
		t.Fatal(err)
	}
	root := r.Styles[r.Root]
	if got := root["font-size"]; got != "20pt" {
		t.Errorf("html font-size = %q, want 20pt", got)
	}
	if got := root["font-family"]; got != "serif" {
		t.Errorf("html font-family = %q, want serif", got)
	}
	st := htmlStyles(t, html, css, nil)
	checks := []struct{ id, prop, want string }{
		{"outer", "margin-top", "3pt"},
		{"inner", "margin-top", "3pt"}, // default: ul ul { margin-top: 0 }
		{"h", "margin-top", "0"},
		{"h", "font-size", "1.5em"}, // defaults still apply
		{"p", "margin-top", "1.5em"},
	}
	for _, c := range checks {
		if got := st[c.id][c.prop]; got != c.want {
			t.Errorf("#%s %s = %q, want %q", c.id, c.prop, got, c.want)
		}
	}
}

func TestContentLeader(t *testing.T) {
	css := `.a::before { content: leader(space) } .b::after { content: leader(dotted) "(F/M)" }
.c::before { content: "x" LEADER('-') "y" } .d::before { content: "plain" }`
	html := `<body><p id="a" class="a">a</p><p id="b" class="b">b</p><p id="c" class="c">c</p><p id="d" class="d">d</p></body>`
	st := htmlStyles(t, html, css, nil)
	checks := []struct{ id, prop, want string }{
		{"a", "before::content", "\x1e \x1f"},
		{"b", "after::content", "\x1e.\x1f(F/M)"},
		{"c", "before::content", "x\x1e-\x1fy"},
		{"d", "before::content", "plain"},
	}
	for _, c := range checks {
		if got := st[c.id][c.prop]; got != c.want {
			t.Errorf("#%s %s = %q, want %q", c.id, c.prop, got, c.want)
		}
	}
}
