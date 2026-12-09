# YAML: Psych is YAML 1.1, compose is YAML 1.2

## Psych reads an unquoted `22:22` as a base-60 number

Ruby's Psych follows YAML 1.1, where digits separated by colons, each after
the first under 60, are a sexagesimal integer. Compose (Go, YAML 1.2) reads
the same text as a string. So a port mapping in a compose file means
something different to each:

```yaml
ports:
  - 22:22      # compose: host 22 to container 22. Psych: 80520
  - 2222:22    # compose: host 2222. Psych: 8000520
  - 8080:80    # both: "8080:80", because 80 isn't under 60
```

Verify (Psych 5.5.0, Ruby 4.0):

```sh
ruby -ryaml -e 'p YAML.safe_load("ports: [22:22, 2222:22, 8080:80]")'
# {"ports" => [80520, 8000520, "8080:80"]}
```

The rule is a regex in `Psych::ScalarScanner#tokenize`
(`/^[-+]?[0-9][0-9_]*(:[0-5]?[0-9]){1,2}$/`, and the same with a fractional
part for floats). No `safe_load` option turns it off: `strict_integer` covers
only the plain integer pattern. Docker's docs warn about the same thing for
YAML 1.1 parsers, and recommend quoting port mappings.

Pedant reads compose files through `Deployments::Compose::Yaml`, whose scanner
returns those strings unchanged. Anything else that reads a file meant for a
YAML 1.2 tool should do the same.

## Psych drops a tag it doesn't know

Compose's merge tags, `!override` and `!reset`, mean "replace what earlier
files set" and "remove it". `safe_load` reads past a tag it has no class for
and keeps only the value, so the meaning is lost without an error:

```sh
ruby -ryaml -e 'p YAML.safe_load("ports: !override [\"8081:80\"]\nname: !reset null\n")'
# {"ports" => ["8081:80"], "name" => nil}
```

A tag is only on the parsed node (`Psych.parse`), so `Deployments::Compose::Yaml`
reads it there, in its own `Psych::Visitors::ToRuby#accept`.
