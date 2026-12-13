package ai.virtus.hushrelay.words

import java.math.BigDecimal

/** The JSON Schema 2020-12 keywords the shared format schemas use (hushrelay-words and hushrelay-meeting), and nothing more:
 * `$ref` into `$defs` (with sibling keywords), `allOf`, `const`, `enum`, `type`, `properties`, `required`, `additionalProperties`,
 * `items`, `minItems`, `maxItems`, `uniqueItems`, `minLength`, `maxLength`, `pattern`, `minimum` and `maximum`. */
internal class SchemaCheck(private val root: Json.Obj) {
    fun check(schema: Json.Obj, value: Json, at: String, errors: MutableList<String>) {
        val s = schema.members
        (s["\$ref"] as Json.Str?)?.let { ref ->
            val name = ref.value.removePrefix("#/\$defs/")
            check(((root.members["\$defs"] as Json.Obj).members[name]) as Json.Obj, value, at, errors)
        }
        (s["allOf"] as Json.Arr?)?.items?.forEach { check(it as Json.Obj, value, at, errors) }
        s["const"]?.let { if (it != value) errors += "$at: not $it" }
        (s["enum"] as Json.Arr?)?.let { if (value !in it.items) errors += "$at: not one of the list" }
        when ((s["type"] as Json.Str?)?.value) {
            "object" -> if (value !is Json.Obj) { errors += "$at: not an object"; return }
            "array" -> if (value !is Json.Arr) { errors += "$at: not a list"; return }
            "string" -> if (value !is Json.Str) { errors += "$at: not a string"; return }
            "boolean" -> if (value !is Json.Bool) { errors += "$at: not a boolean"; return }
            "integer" -> if (value !is Json.Num || BigDecimal(value.text).stripTrailingZeros().scale() > 0) { errors += "$at: not an integer"; return }
        }
        if (value is Json.Num) {
            (s["minimum"] as Json.Num?)?.let { if (BigDecimal(value.text) < BigDecimal(it.text)) errors += "$at: below ${it.text}" }
            (s["maximum"] as Json.Num?)?.let { if (BigDecimal(value.text) > BigDecimal(it.text)) errors += "$at: above ${it.text}" }
        }
        if (value is Json.Obj) {
            val properties = (s["properties"] as Json.Obj?)?.members.orEmpty()
            (s["required"] as Json.Arr?)?.items?.forEach { if ((it as Json.Str).value !in value.members) errors += "$at: no ${it.value}" }
            for ((key, member) in value.members) {
                val sub = properties[key]
                if (sub != null) check(sub as Json.Obj, member, "$at.$key", errors)
                else if (s["additionalProperties"] == Json.Bool(false)) errors += "$at: $key not allowed"
            }
        }
        if (value is Json.Arr) {
            (s["minItems"] as Json.Num?)?.let { if (value.items.size < it.text.toInt()) errors += "$at: too few" }
            (s["maxItems"] as Json.Num?)?.let { if (value.items.size > it.text.toInt()) errors += "$at: too many" }
            if (s["uniqueItems"] == Json.Bool(true) && value.items.toSet().size != value.items.size) errors += "$at: repeated"
            (s["items"] as Json.Obj?)?.let { items -> value.items.forEachIndexed { i, item -> check(items, item, "$at[$i]", errors) } }
        }
        if (value is Json.Str) {
            val length = value.value.codePointCount(0, value.value.length)
            (s["minLength"] as Json.Num?)?.let { if (length < it.text.toInt()) errors += "$at: too short" }
            (s["maxLength"] as Json.Num?)?.let { if (length > it.text.toInt()) errors += "$at: too long" }
            (s["pattern"] as Json.Str?)?.let { if (!Regex(it.value).containsMatchIn(value.value)) errors += "$at: fails ${it.value}" }
        }
    }
}
