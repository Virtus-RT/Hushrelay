//! Labs › Export meetings as text and subtitles strings: the Labs card, the
//! Export as menu and its formats, and the save dialog.
//!
//! Not yet reviewed by native speakers, like their neighbouring tables.

/// Columns: Polish, Chinese (Simplified), Japanese, German, Spanish, Ukrainian.
#[rustfmt::skip]
pub(super) const TRANSLATIONS: &[(&str, [&str; 6])] = &[
    ("Export meetings as text and subtitles", ["Eksport spotkań jako tekst i napisy", "将会议导出为文本和字幕", "会議をテキストと字幕で書き出す", "Meetings als Text und Untertitel exportieren", "Exportar reuniones como texto y subtítulos", "Експорт зустрічей як тексту й субтитрів"]),
    ("Export a finished meeting as Markdown, plain text, text with timestamps or speakers, SRT, or WebVTT", ["Eksportuj zakończone spotkanie jako Markdown, zwykły tekst, tekst ze znacznikami czasu lub rozmówcami, SRT albo WebVTT", "将已结束的会议导出为 Markdown、纯文本、带时间戳或发言人的文本、SRT 或 WebVTT", "終了した会議を Markdown、プレーンテキスト、タイムスタンプ付きまたは話者付きのテキスト、SRT、WebVTT で書き出します", "Ein beendetes Meeting als Markdown, reinen Text, Text mit Zeitstempeln oder Sprechern, SRT oder WebVTT exportieren", "Exporta una reunión terminada como Markdown, texto sin formato, texto con marcas de tiempo o interlocutores, SRT o WebVTT", "Експортуйте завершену зустріч як Markdown, звичайний текст, текст із часовими мітками або мовцями, SRT чи WebVTT"]),
    ("Export as", ["Eksportuj jako", "导出为", "書き出し形式", "Exportieren als", "Exportar como", "Експортувати як"]),
    ("Export meeting", ["Eksportuj spotkanie", "导出会议", "会議を書き出す", "Meeting exportieren", "Exportar reunión", "Експортувати зустріч"]),
    ("Markdown", ["Markdown", "Markdown", "Markdown", "Markdown", "Markdown", "Markdown"]),
    ("Plain text", ["Zwykły tekst", "纯文本", "プレーンテキスト", "Reiner Text", "Texto sin formato", "Звичайний текст"]),
    ("Text with timestamps", ["Tekst ze znacznikami czasu", "带时间戳的文本", "タイムスタンプ付きテキスト", "Text mit Zeitstempeln", "Texto con marcas de tiempo", "Текст із часовими мітками"]),
    ("Text with speakers", ["Tekst z rozmówcami", "带发言人的文本", "話者付きテキスト", "Text mit Sprechern", "Texto con interlocutores", "Текст із мовцями"]),
    ("SRT subtitles", ["Napisy SRT", "SRT 字幕", "SRT 字幕", "SRT-Untertitel", "Subtítulos SRT", "Субтитри SRT"]),
    ("WebVTT subtitles", ["Napisy WebVTT", "WebVTT 字幕", "WebVTT 字幕", "WebVTT-Untertitel", "Subtítulos WebVTT", "Субтитри WebVTT"]),
];

pub(super) const FRENCH: &[(&str, &str)] = &[
    (
        "Export meetings as text and subtitles",
        "Exporter les réunions en texte et sous-titres",
    ),
    (
        "Export a finished meeting as Markdown, plain text, text with timestamps or speakers, SRT, or WebVTT",
        "Exportez une réunion terminée en Markdown, texte brut, texte avec horodatage ou intervenants, SRT ou WebVTT",
    ),
    ("Export as", "Exporter en"),
    ("Export meeting", "Exporter la réunion"),
    ("Markdown", "Markdown"),
    ("Plain text", "Texte brut"),
    ("Text with timestamps", "Texte avec horodatage"),
    ("Text with speakers", "Texte avec intervenants"),
    ("SRT subtitles", "Sous-titres SRT"),
    ("WebVTT subtitles", "Sous-titres WebVTT"),
];

pub(super) const PORTUGUESE: &[(&str, &str)] = &[
    (
        "Export meetings as text and subtitles",
        "Exportar reuniões como texto e legendas",
    ),
    (
        "Export a finished meeting as Markdown, plain text, text with timestamps or speakers, SRT, or WebVTT",
        "Exporte uma reunião concluída como Markdown, texto simples, texto com marcas de tempo ou participantes, SRT ou WebVTT",
    ),
    ("Export as", "Exportar como"),
    ("Export meeting", "Exportar reunião"),
    ("Markdown", "Markdown"),
    ("Plain text", "Texto simples"),
    ("Text with timestamps", "Texto com marcas de tempo"),
    ("Text with speakers", "Texto com participantes"),
    ("SRT subtitles", "Legendas SRT"),
    ("WebVTT subtitles", "Legendas WebVTT"),
];

pub(super) const RUSSIAN: &[(&str, &str)] = &[
    (
        "Export meetings as text and subtitles",
        "Экспорт встреч в текст и субтитры",
    ),
    (
        "Export a finished meeting as Markdown, plain text, text with timestamps or speakers, SRT, or WebVTT",
        "Экспортируйте завершённую встречу в Markdown, обычный текст, текст с отметками времени или говорящими, SRT или WebVTT",
    ),
    ("Export as", "Экспортировать как"),
    ("Export meeting", "Экспорт встречи"),
    ("Markdown", "Markdown"),
    ("Plain text", "Обычный текст"),
    ("Text with timestamps", "Текст с отметками времени"),
    ("Text with speakers", "Текст с говорящими"),
    ("SRT subtitles", "Субтитры SRT"),
    ("WebVTT subtitles", "Субтитры WebVTT"),
];

pub(super) const HUNGARIAN: &[(&str, &str)] = &[
    (
        "Export meetings as text and subtitles",
        "Megbeszélések exportálása szövegként és feliratként",
    ),
    (
        "Export a finished meeting as Markdown, plain text, text with timestamps or speakers, SRT, or WebVTT",
        "Egy befejezett megbeszélés exportálása Markdown, egyszerű szöveg, időbélyeges vagy beszélőkkel jelölt szöveg, SRT vagy WebVTT formátumban",
    ),
    ("Export as", "Exportálás mint"),
    ("Export meeting", "Megbeszélés exportálása"),
    ("Markdown", "Markdown"),
    ("Plain text", "Egyszerű szöveg"),
    ("Text with timestamps", "Szöveg időbélyegekkel"),
    ("Text with speakers", "Szöveg beszélőkkel"),
    ("SRT subtitles", "SRT-felirat"),
    ("WebVTT subtitles", "WebVTT-felirat"),
];

pub(super) const TURKISH: &[(&str, &str)] = &[
    (
        "Export meetings as text and subtitles",
        "Toplantıları metin ve altyazı olarak dışa aktar",
    ),
    (
        "Export a finished meeting as Markdown, plain text, text with timestamps or speakers, SRT, or WebVTT",
        "Biten bir toplantıyı Markdown, düz metin, zaman damgalı veya konuşmacılı metin, SRT ya da WebVTT olarak dışa aktarın",
    ),
    ("Export as", "Farklı dışa aktar"),
    ("Export meeting", "Toplantıyı dışa aktar"),
    ("Markdown", "Markdown"),
    ("Plain text", "Düz metin"),
    ("Text with timestamps", "Zaman damgalı metin"),
    ("Text with speakers", "Konuşmacılı metin"),
    ("SRT subtitles", "SRT altyazısı"),
    ("WebVTT subtitles", "WebVTT altyazısı"),
];
