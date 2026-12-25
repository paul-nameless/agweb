import Testing
import AgwebCore

@Test func evalCodeThatOnlyReads() {
    for code in ["1", "document.title", "location.href", "scrollY", "document.querySelectorAll('a').length", "(el) => el.value", "a.length >= 3 && a[0] !== b",
                 "[...document.querySelectorAll('article')].map(a => ({title: a.querySelector('h2')?.innerText, url: a.querySelector('a')?.href}))",
                 "document.querySelector('a[href*=\"x=1\"]:not(.y)').getAttribute('href');", "el => el.closest(\"li:nth-child(2):has(> a)\")?.id",
                 "(() => { const r = document.querySelector('h1').getBoundingClientRect(); return [r.x, r.y] })()",
                 "() => { const out = [], seen = new Set(); for (const e of document.links) { seen.add(e.host); out.push(e.href) } return out }",
                 "(() => { function walk(n) { return [...n.children].map(c => walk(c)) } return JSON.stringify(walk(document.body)) })()",
                 "() => { const search = s => document.title.includes(s); return search('foo') }", "['2', '1'].map(Number).filter(Boolean).sort()",
                 "[...document.links]\n  .sort((a, b) => a.text.localeCompare(b.text))\n  .map(function (a) { return a.href })",
                 "Object.entries({a: 1}).map(([k, v]) => k + v).join()", "document.title.replace(/(\\d+)/, '').replace('a', 'b').split(' ')",
                 "getComputedStyle(document.body).color + window.matchMedia('(prefers-color-scheme: dark)').matches",
                 "() => { const id = e => e.id; return [...document.links].map(id) }"] {
        #expect(EvalCode.onlyReads(code), "\(code)")
    }
}

/// Each of these can leave the page a little later, or runs a function of the page's own that can.
@Test func evalCodeThatMayAct() {
    for code in ["location.href = '/x'", "location = '/x'", "location['href'] = '/x'", "document.links[0].click()", "document.links[0]['click']()", "el => el.dispatchEvent(new Event('x'))",
                 "history.back()", "setTimeout(() => 1, 20)", "fetch('/x').then(r => r.text())", "app.save()", "app.save", "logout", "app?.save?.()", "(app.save)()", "$('#a').trigger('click')",
                 "router.push('/x')", "() => { const out = []; router.push(out) }", "input.value = 'x'", "box.scrollTop += 100", "counter.n++", "new Image().src = '/x'",
                 "(() => { const go = () => app.save(); go() })()", String(repeating: "1 + ", count: 6000) + "1",
                 // A page's own function under a built-in's name.
                 "search('foo')", "test()", "filter('new')", "item(3)", "window.search('foo')", "self.test?.()", "[...find('x')]", "{a:not(1)}", "querySelector('a:not(.b)', not(1))",
                 "app.search('x')", "grid.sort('name')", "grid.filter('new')", "list.find(3)", "links.forEach(app.open)", "[...document.links].forEach(open)",
                 "location.replace('/x')", "window.location.replace(base + next())", "location.replace(a, b)", "router.replace('/x')", "router.replace({ name: 'x', id: 1 })", "nav.replace('/x', { scroll: false })", "history.replace('/x', state)"] {
        #expect(!EvalCode.onlyReads(code), "\(code.prefix(80))")
    }
}
