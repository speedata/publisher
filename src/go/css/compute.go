package css

import (
	"fmt"
	"log/slog"
	"maps"
	"sort"
	"strings"

	"github.com/PuerkitoBio/goquery"
	"github.com/andybalholm/cascadia"
	"github.com/speedata/css/scanner"
	"golang.org/x/net/html"
)

// selRule keeps a parsed selector and the rule list for a single block.
type selRule struct {
	selector cascadia.Sel
	rule     []qrule
}

// specRules holds the selectors of one origin grouped by specificity.
type specRules struct {
	bySpec map[int][]selRule
	specs  []int // ascending
}

// collectRules groups the selectors of the stylesheets by specificity.
func collectRules(stylesheets ...sBlock) *specRules {
	ret := &specRules{bySpec: map[int][]selRule{}}
	for _, stylesheet := range stylesheets {
		for _, block := range stylesheet.Blocks {
			selector := sourceString(block.ComponentValues)
			for _, sel := range parseSelectorGroup(selector) {
				sp := sel.Specificity()
				s := sp[0]*100 + sp[1]*10 + sp[2]
				ret.bySpec[s] = append(ret.bySpec[s], selRule{selector: sel, rule: block.Rules})
			}
		}
	}
	for s := range ret.bySpec {
		ret.specs = append(ret.specs, s)
	}
	sort.Ints(ret.specs)
	return ret
}

// nodeVirtAttrs is a per-call scratch pad mapping nodes to their "virtual attributes".
// Keep it unexported and reset per FillComputedMaps call (not global state).
var nodeVirtAttrs = map[*html.Node][]html.Attribute{}

// FillComputedMaps populates r.Styles and r.Attributes based on:
// - original attributes (non-style),
// - inline style attribute,
// - stylesheet rules applied by ascending specificity.
// It does NOT mutate the DOM.
func (c *CSS) FillComputedMaps(r *Result) error {
	nodeVirtAttrs := make(map[*html.Node][]html.Attribute)
	varState := make(map[*html.Node]*nodeVarState)
	inlineStyles := make(map[*html.Node][]qrule)
	haveVars := false
	state := func(n *html.Node) *nodeVarState {
		st := varState[n]
		if st == nil {
			st = &nodeVarState{haveVars: &haveVars}
			varState[n] = st
		}
		return st
	}

	if c.document == nil {
		return fmt.Errorf("document not loaded")
	}
	doc := c.document.Get(0)
	if doc == nil {
		return fmt.Errorf("empty document")
	}

	// 1) Collect all selectors grouped by specificity, separately for the
	//    built-in defaults and for the stylesheets of the document. As in a
	//    browser the defaults are a separate origin: every rule of the
	//    document wins over them, regardless of the specificity.
	defaults := collectRules(c.defaults)
	author := collectRules(c.Stylesheet...)

	// 2) Build a virtual attribute slice per node.
	//    Start by traversing the DOM and initializing entries.
	goDoc := c.document // for goquery traversals
	goDoc.Find("*").Each(func(_ int, sel *goquery.Selection) {
		for _, n := range sel.Nodes {
			if n.Type != html.ElementNode {
				continue
			}
			// Initialize maps
			if _, ok := r.Styles[n]; !ok {
				r.Styles[n] = make(map[string]string)
			}
			if _, ok := r.Attributes[n]; !ok {
				r.Attributes[n] = make(map[string]string)
			}

			// Build virtual attribute list for this node:
			// - copy original (except style)
			// - later append matched rules as !props in ascending specificity
			// - then append the style attribute as !props, it wins over
			//   the rules
			virt := make([]html.Attribute, 0, len(n.Attr)+8)

			// Copy original attributes excluding "style"
			for _, a := range n.Attr {
				if a.Key == "style" {
					continue
				}
				virt = append(virt, a)
			}

			if styleStr, has := sel.Attr("style"); has && styleStr != "" {
				inlineStyles[n] = consumeBlock(parseCSSString(styleStr), true).Rules
			}

			nodeVirtAttrs[n] = virt
		}
	})

	// 3) Apply stylesheet rules by ascending specificity, append as !props.
	//    For equal specificity, insertion order is the source order.
	//    The defaults come first, the rules of the document after them.
	//    The style attribute (kept as a single "layer") wins over the
	//    stylesheet rules. Declarations with !important come after all
	//    others, again rules first, then the style attribute.
	apply := func(rules *specRules, important bool) {
		for _, s := range rules.specs {
			for _, sr := range rules.bySpec[s] {
				// Find all nodes matching this selector.
				for _, n := range cascadia.QueryAll(doc, sr.selector) {
					// Build prefix for pseudo-element
					var prefix string
					if pe := sr.selector.PseudoElement(); pe != "" {
						prefix = pe + "::"
					}
					virt := nodeVirtAttrs[n]
					st := state(n)
					for _, single := range sr.rule {
						if isImportant(single.Value) == important {
							virt = st.add(virt, prefix, single, false)
						}
					}
					nodeVirtAttrs[n] = virt
				}
			}
		}
	}
	for _, important := range []bool{false, true} {
		if !important {
			apply(defaults, false)
		}
		apply(author, important)

		for n, rules := range inlineStyles {
			st := state(n)
			virt := nodeVirtAttrs[n]
			for _, single := range rules {
				if isImportant(single.Value) == important {
					virt = st.add(virt, "", single, true)
				}
			}
			nodeVirtAttrs[n] = virt
		}
	}

	// 3b) Custom properties: inherit them from the root down and replace
	//     the var() references.
	if haveVars || len(c.InitialVars) > 0 {
		resolveNodeVars(doc, c.InitialVars, varState, nodeVirtAttrs)
	}

	// 4) Final pass: resolveAttributes(virt) -> styles + attributes, store in r.
	for n, virt := range nodeVirtAttrs {
		styles, attrs := resolveAttributes(virt)

		// Ensure destination maps exist before writing
		if r.Styles[n] == nil {
			r.Styles[n] = make(map[string]string, len(styles))
		}
		if r.Attributes[n] == nil {
			r.Attributes[n] = make(map[string]string, len(attrs))
		}

		// Copy styles (computed)
		for k, v := range styles {
			r.Styles[n][k] = v
		}

		// Copy attributes (non-style)
		for k, v := range attrs {
			r.Attributes[n][k] = v
		}
	}
	return nil
}

// nodeVarState collects the custom properties and the var() references of
// an element.
type nodeVarState struct {
	// custom property declarations per pseudo element prefix ("" for the
	// element itself), cascade order
	decls map[string][]varDecl
	// custom property declarations of the style attribute
	inline []varDecl
	// declarations with var() references, the value is filled in later
	refs     []varRef
	haveVars *bool
}

// varRef is a declaration whose value contains var(). idx is the position
// in the virtual attribute list.
type varRef struct {
	idx    int
	key    string // property name without prefix
	prefix string // pseudo element prefix such as "before::"
	src    string // source text of the value
}

// htmlValue serializes the value of a declaration for the HTML renderer.
func htmlValue(key string, toks tokenstream) string {
	if key == "content" {
		toks = withoutAltText(toks)
		if v, ok := contentWithLeaders(toks); ok {
			return v
		}
	}
	v := stringValue(toks)
	switch key {
	case "content", "list-style-type":
		v = trimQuotes(v)
	}
	return v
}

// Markers around the string of a leader() in a content value. The Lua side
// (html.lua) splits the value at these characters.
const (
	leaderStart = "\x1e"
	leaderEnd   = "\x1f"
)

// contentWithLeaders returns the content value for a list of strings and
// leader() functions (CSS Generated Content), for example
// leader(dotted) "(F/M)". Each leader becomes its string between
// leaderStart and leaderEnd. The second value is false if there is no
// leader() in the value, then the value is handled as before.
func contentWithLeaders(toks tokenstream) (string, bool) {
	found := false
	for _, tok := range toks {
		if tok.Type == scanner.Function && strings.EqualFold(tok.Value, "leader") {
			found = true
			break
		}
	}
	if !found {
		return "", false
	}
	var sb strings.Builder
	for i := 0; i < len(toks); i++ {
		tok := toks[i]
		switch {
		case tok.Type == scanner.String:
			sb.WriteString(tok.Value)
		case tok.Type == scanner.S:
			// white space between the parts
		case tok.Type == scanner.Function && strings.EqualFold(tok.Value, "leader"):
			leader := ""
			for i++; i < len(toks); i++ {
				arg := toks[i]
				if arg.Type == scanner.Delim && arg.Value == ")" {
					break
				}
				switch arg.Type {
				case scanner.String:
					leader = arg.Value
				case scanner.Ident:
					switch strings.ToLower(arg.Value) {
					case "dotted":
						leader = "."
					case "solid":
						leader = "_"
					case "space":
						leader = " "
					default:
						slog.Warn("unknown leader type", "value", arg.Value)
					}
				}
			}
			if leader != "" {
				sb.WriteString(leaderStart + leader + leaderEnd)
			}
		default:
			slog.Warn("unhandled CSS token in content with leader()", "type", tok.Type, "value", tok.Value)
		}
	}
	return sb.String(), true
}

// withoutAltText removes the alternative text from a content value such as
// "\f015" / "Home": everything from the first "/" outside of parentheses.
func withoutAltText(toks tokenstream) tokenstream {
	depth := 0
	for i, tok := range toks {
		switch {
		case tok.Type == scanner.Function || tok.Type == scanner.Delim && tok.Value == "(":
			depth++
		case tok.Type == scanner.Delim && tok.Value == ")" && depth > 0:
			depth--
		case tok.Type == scanner.Delim && tok.Value == "/" && depth == 0:
			return toks[:i]
		}
	}
	return toks
}

// isImportant reports whether the value tokens end with !important.
func isImportant(toks tokenstream) bool {
	_, important := splitImportant(toks)
	return important
}

// add appends a declaration to the virtual attribute list virt and returns
// the new list. Custom properties are kept in st. A trailing !important is
// removed from the value, the caller takes care of the order.
func (st *nodeVarState) add(virt []html.Attribute, prefix string, single qrule, inline bool) []html.Attribute {
	single.Value, _ = splitImportant(single.Value)
	// The scanner splits "--name" into "-" and "-name", stringValue does
	// not restore it, so check the source text.
	if name := sourceString(single.Key); isCustomProperty(name) {
		d := varDecl{name: name, value: sourceString(single.Value)}
		if inline {
			st.inline = append(st.inline, d)
		} else {
			if st.decls == nil {
				st.decls = map[string][]varDecl{}
			}
			st.decls[prefix] = append(st.decls[prefix], d)
		}
		*st.haveVars = true
		return virt
	}
	key := stringValue(single.Key)
	if src := sourceString(single.Value); hasVar(src) {
		st.refs = append(st.refs, varRef{idx: len(virt), key: key, prefix: prefix, src: src})
		*st.haveVars = true
		return append(virt, html.Attribute{Key: "!" + prefix + key})
	}
	return append(virt, html.Attribute{Key: "!" + prefix + key, Val: htmlValue(key, single.Value)})
}

// resolveNodeVars computes the custom properties of every element below n
// and fills in the values of the declarations with var(). Declarations that
// cannot be resolved are removed from the virtual attribute lists. The root
// element inherits the initial values (from the layout commands around the
// HTML content), and they win over its own declarations: :root matches the
// root of the layout chain as well as the html element, a :root rule must
// not reset the values of the layout commands in between.
func resolveNodeVars(n *html.Node, initial map[string]string, varState map[*html.Node]*nodeVarState, nodeVirtAttrs map[*html.Node][]html.Attribute) {
	warned := map[string]bool{}
	warnAll := func(errs []error) {
		for _, err := range errs {
			warnDropped(warned, "", err)
		}
	}
	var walk func(n *html.Node, inherited map[string]string)
	walk = func(n *html.Node, inherited map[string]string) {
		vars := inherited
		if st := varState[n]; st != nil && n.Type == html.ElementNode {
			var errs []error
			if len(st.decls[""])+len(st.inline) > 0 {
				own := append(append([]varDecl{}, st.decls[""]...), st.inline...)
				vars, errs = computeVars(inherited, own)
				warnAll(errs)
				if n.Parent != nil && n.Parent.Type == html.DocumentNode && len(initial) > 0 {
					// vars is a new map here
					maps.Copy(vars, initial)
				}
			}
			if len(st.refs) > 0 {
				virt := nodeVirtAttrs[n]
				pseudoVars := map[string]map[string]string{"": vars}
				drop := map[int]bool{}
				for _, ref := range st.refs {
					pv, ok := pseudoVars[ref.prefix]
					if !ok {
						pv, errs = computeVars(vars, st.decls[ref.prefix])
						warnAll(errs)
						pseudoVars[ref.prefix] = pv
					}
					val, err := resolveValue(ref.src, pv)
					if err != nil {
						warnDropped(warned, ref.prefix+ref.key, err)
						drop[ref.idx] = true
						continue
					}
					virt[ref.idx].Val = htmlValue(ref.key, parseCSSString(val))
				}
				if len(drop) > 0 {
					kept := virt[:0]
					for i, a := range virt {
						if !drop[i] {
							kept = append(kept, a)
						}
					}
					virt = kept
				}
				nodeVirtAttrs[n] = virt
			}
		}
		for c := n.FirstChild; c != nil; c = c.NextSibling {
			walk(c, vars)
		}
	}
	walk(n, initial)
}
