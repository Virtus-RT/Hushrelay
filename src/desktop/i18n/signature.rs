//! Labs › Signature's strings, kept beside the main tables so those stay
//! under the source cap. Columns: Polish, Chinese (Simplified), Japanese,
//! German, Spanish, Ukrainian.

/// Columns: Polish, Chinese (Simplified), Japanese, German, Spanish,
/// Ukrainian.
#[rustfmt::skip]
pub(super) const TRANSLATIONS: &[(&str, [&str; 6])] = &[
    ("Signature", ["Podpis", "签名", "署名", "Signatur", "Firma", "Підпис"]),
    (
        "Add a line to the end of each dictation, such as \"Sent from Hushrelay\"",
        [
            "Dodawaj wiersz na końcu każdego dyktowania, np. „Sent from Hushrelay”",
            "在每次听写末尾添加一行，例如“Sent from Hushrelay”",
            "各音声入力の末尾に「Sent from Hushrelay」などの一行を追加します",
            "Füge am Ende jedes Diktats eine Zeile wie „Sent from Hushrelay“ hinzu",
            "Añade una línea al final de cada dictado, como «Sent from Hushrelay»",
            "Додавайте рядок у кінець кожного диктування, наприклад «Sent from Hushrelay»",
        ],
    ),
    ("Use one line", ["Użyj jednego wiersza", "请使用一行", "1 行にしてください", "Verwende eine Zeile", "Usa una sola línea", "Використовуйте один рядок"]),
    (
        "Put it on the same line",
        [
            "Umieść w tym samym wierszu",
            "放在同一行",
            "同じ行に続けて入力",
            "In dieselbe Zeile setzen",
            "Poner en la misma línea",
            "Додавати в тому самому рядку",
        ],
    ),
    (
        "Use 200 characters or fewer",
        [
            "Użyj maksymalnie 200 znaków",
            "请使用不超过 200 个字符",
            "200 文字以内にしてください",
            "Verwende höchstens 200 Zeichen",
            "Usa 200 caracteres o menos",
            "Використовуйте не більше 200 символів",
        ],
    ),
];

#[rustfmt::skip]
pub(super) const FRENCH: &[(&str, &str)] = &[
    ("Signature", "Signature"),
    (
        "Add a line to the end of each dictation, such as \"Sent from Hushrelay\"",
        "Ajoutez une ligne à la fin de chaque dictée, par exemple « Sent from Hushrelay »",
    ),
    ("Use one line", "Utilisez une seule ligne"),
    ("Use 200 characters or fewer", "Utilisez 200 caractères ou moins"),
    ("Put it on the same line", "Mettre sur la même ligne"),
];

#[rustfmt::skip]
pub(super) const PORTUGUESE: &[(&str, &str)] = &[
    ("Signature", "Assinatura"),
    (
        "Add a line to the end of each dictation, such as \"Sent from Hushrelay\"",
        "Adicione uma linha ao final de cada ditado, como “Sent from Hushrelay”",
    ),
    ("Use one line", "Use uma linha só"),
    ("Use 200 characters or fewer", "Use no máximo 200 caracteres"),
    ("Put it on the same line", "Colocar na mesma linha"),
];

#[rustfmt::skip]
pub(super) const RUSSIAN: &[(&str, &str)] = &[
    ("Signature", "Подпись"),
    (
        "Add a line to the end of each dictation, such as \"Sent from Hushrelay\"",
        "Добавляйте строку в конец каждого диктанта, например «Sent from Hushrelay»",
    ),
    ("Use one line", "Используйте одну строку"),
    ("Use 200 characters or fewer", "Используйте не более 200 символов"),
    ("Put it on the same line", "Добавлять в ту же строку"),
];

/// Hungarian, for the strings above.
#[rustfmt::skip]
pub(super) const HUNGARIAN: &[(&str, &str)] = &[
    ("Signature", "Aláírás"),
    (
        "Add a line to the end of each dictation, such as \"Sent from Hushrelay\"",
        "Adjon hozzá egy sort minden diktálás végéhez, például: „Sent from Hushrelay”",
    ),
    ("Use one line", "Használjon egy sort"),
    ("Use 200 characters or fewer", "Használjon legfeljebb 200 karaktert"),
    ("Put it on the same line", "Ugyanabba a sorba kerüljön"),
];

#[rustfmt::skip]
pub(super) const TURKISH: &[(&str, &str)] = &[
    ("Signature", "İmza"),
    ("Add a line to the end of each dictation, such as \"Sent from Hushrelay\"", "Her diktenin sonuna “Sent from Hushrelay” gibi bir satır ekleyin"),
    ("Use one line", "Tek satır kullanın"),
    ("Use 200 characters or fewer", "En fazla 200 karakter kullanın"),
    ("Put it on the same line", "Aynı satıra ekle"),
];
