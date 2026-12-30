# Site lists

A site list says what Toque should do on particular sites: stop a request, hide a box, forget a counter. It is a text
file in a small format of Toque's own. A list is a bolt-on: Toque comes without any, and never downloads one.

```
toque lists add FILE.txt          add a list, or replace the one with the same file name
toque lists add FILE.txt --check  only say what it would do, or what is wrong with it
toque lists remove NAME           take one off
toque lists                       everything in use, site lists last
```

A list you add works from each page's next load. The files are in `site-lists/` in Toque's home; after changing one
there by hand, run `toque lists convert`.

## The format

```
name: Example papers

# A line that starts with # is a note.
example.com example.org
  block script /newsletter/*.js
  hide div.sign-up, #offer
  forget cookies visits

everywhere except example.net
  block script widgets.example
```

First `name:`, and if you like `group: paywalls`, which puts the list under the switch "Block paywalls" in Settings. Then the
sites, one or more to a line; each covers its subdomains too. Under them, set in by a space or more, what to do there.

| Action | What it does |
|---|---|
| `block [KIND] ADDRESS` | stops requests to an address. KIND is `script`, `request`, `style`, `image`, `frame`, `media` or `font`; without one, any |
| `allow [KIND] ADDRESS` | lets through what another list blocks |
| `hide SELECTOR` | hides what a CSS selector picks out |
| `remove SELECTOR` | takes it out of the page |
| `style SELECTOR { height: auto }` | sets plain values of a few properties: size, overflow, position, margin, colour, filter, visibility |
| `drop class NAME … from SELECTOR` | takes classes off |
| `drop attribute NAME … from SELECTOR` | takes attributes off |
| `forget cookies [NAME …]` | removes cookies the page's scripts can see; without a name, all of them, which can sign you out there |
| `forget storage [NAME …]` | the same for what the page has stored |
| `stop inline scripts [at PATH]` | the scripts written into the page itself don't run; its script files do |
| `set some.name to VALUE` | holds a variable of the page at `true`, `false`, `0`, `1`, `nothing`, `{}` or `[]` |

An ADDRESS is a host with or without a path (`widgets.example/box/`), or a path on the site itself (`/newsletter/*.js`),
found anywhere in the address. `*` stands for anything, and `|` at the end means the address ends there. A name or a PATH is
matched whole from its start, with `*` too. Each may instead be `~` and a regular expression.

`everywhere` can only have `block` under it. An address with a host is then stopped on every site but its own.

On a site it names, a list has the last word over the filter lists Toque downloads. Your own rules (`toque rules`) have it over
both.

## What a list can't do

The filter lists other people publish can run scripts in a page. This format has no way to say that, nor to send a
request somewhere else, load anything, change an address, or put text in a page. So a list from someone else can at worst break a site
or hide something you wanted. A file with a line Toque doesn't know is refused whole, with the line.
