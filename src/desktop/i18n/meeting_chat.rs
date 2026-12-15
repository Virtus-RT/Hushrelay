//! Labs › Chat with a meeting strings: the Labs card and the questions and
//! answers under a finished recording's summary (macOS).
//!
//! Not yet reviewed by native speakers, like their neighbouring tables.

/// Columns: Polish, Chinese (Simplified), Japanese, German, Spanish, Ukrainian.
#[rustfmt::skip]
pub(super) const TRANSLATIONS: &[(&str, [&str; 6])] = &[
    ("Chat with a meeting", ["Rozmowa o spotkaniu", "与会议对话", "会議について質問", "Mit einem Meeting chatten", "Conversar sobre una reunión", "Чат про зустріч"]),
    ("Ask Apple Intelligence about a finished recording. Answers cite its lines, and nothing is saved", ["Pytaj Apple Intelligence o zakończone nagranie. Odpowiedzi cytują jego wiersze i nic nie jest zapisywane", "向 Apple 智能询问已完成的录音。回答会引用其中的语句，且不会保存任何内容", "完了した録音について Apple Intelligence に質問します。回答は録音の行を引用し、何も保存されません", "Frag Apple Intelligence zu einer fertigen Aufnahme. Antworten zitieren ihre Zeilen, und nichts wird gespeichert", "Pregunta a Apple Intelligence sobre una grabación terminada. Las respuestas citan sus líneas y no se guarda nada", "Запитуйте Apple Intelligence про завершений запис. Відповіді цитують його рядки, і нічого не зберігається"]),
    ("Ask about this meeting", ["Zapytaj o to spotkanie", "询问此会议", "この会議について質問", "Zu diesem Meeting fragen", "Preguntar sobre esta reunión", "Запитати про цю зустріч"]),
    ("Question", ["Pytanie", "问题", "質問", "Frage", "Pregunta", "Запитання"]),
    ("What did we decide?", ["Co postanowiliśmy?", "我们决定了什么？", "何を決めましたか？", "Was haben wir entschieden?", "¿Qué decidimos?", "Що ми вирішили?"]),
    ("Ask", ["Zapytaj", "询问", "質問する", "Fragen", "Preguntar", "Запитати"]),
    ("Answers come from Apple Intelligence on this Mac and cite the lines they use. Check them against the transcript. Questions and answers aren't saved.", ["Odpowiedzi pochodzą od Apple Intelligence na tym Macu i cytują wiersze, z których korzystają. Sprawdź je z transkrypcją. Pytania i odpowiedzi nie są zapisywane.", "回答来自这台 Mac 上的 Apple 智能，并引用所依据的语句。请对照转写核实。问题和回答不会被保存。", "回答はこの Mac 上の Apple Intelligence によるもので、使った行を引用します。文字起こしと照らし合わせて確認してください。質問と回答は保存されません。", "Antworten kommen von Apple Intelligence auf diesem Mac und zitieren die Zeilen, die sie nutzen. Prüfe sie am Transkript. Fragen und Antworten werden nicht gespeichert.", "Las respuestas vienen de Apple Intelligence en este Mac y citan las líneas que usan. Compruébalas con la transcripción. Las preguntas y respuestas no se guardan.", "Відповіді надає Apple Intelligence на цьому Mac і цитує рядки, які використовує. Звіряйте їх із транскрипцією. Запитання й відповіді не зберігаються."]),
    ("Answering on this Mac…", ["Odpowiadanie na tym Macu…", "正在这台 Mac 上回答…", "この Mac で回答中…", "Antwort auf diesem Mac…", "Respondiendo en este Mac…", "Відповідь на цьому Mac…"]),
    ("Sentences left out for citing no line the model read: {}", ["Pominięte zdania bez cytatu z wiersza, który model przeczytał: {}", "因未引用模型读过的语句而省略的句子：{}", "モデルが読んだ行を引用していないため省いた文：{}", "Weggelassene Sätze ohne Zitat einer gelesenen Zeile: {}", "Frases omitidas por no citar ninguna línea leída por el modelo: {}", "Пропущені речення без посилання на прочитаний моделлю рядок: {}"]),
    ("The meeting doesn't seem to say.", ["Wygląda na to, że spotkanie o tym nie mówi.", "会议中似乎没有提到。", "会議ではそのことに触れていないようです。", "Das Meeting scheint dazu nichts zu sagen.", "La reunión no parece decirlo.", "Схоже, на зустрічі про це не йшлося."]),
    ("That needed more of the meeting than Apple Intelligence can read at once. Ask about one part of it.", ["To wymagało więcej spotkania, niż Apple Intelligence może przeczytać naraz. Zapytaj o jedną jego część.", "这需要读取的会议内容超出了 Apple 智能一次能读的量。请询问其中某一部分。", "Apple Intelligence が一度に読める量を超える会議内容が必要でした。一部分について質問してください。", "Dafür war mehr vom Meeting nötig, als Apple Intelligence auf einmal lesen kann. Frag nach einem Teil davon.", "Eso necesitaba más de la reunión de lo que Apple Intelligence puede leer a la vez. Pregunta por una parte.", "Для цього потрібно більше зустрічі, ніж Apple Intelligence може прочитати за раз. Запитайте про одну її частину."]),
    ("Apple Intelligence declined to answer that.", ["Apple Intelligence odmówiło odpowiedzi.", "Apple 智能拒绝回答这个问题。", "Apple Intelligence はこの質問への回答を断りました。", "Apple Intelligence hat die Antwort abgelehnt.", "Apple Intelligence se negó a responder.", "Apple Intelligence відмовилася відповідати."]),
    ("Apple Intelligence couldn't answer now. Try again in a moment.", ["Apple Intelligence nie mogło teraz odpowiedzieć. Spróbuj za chwilę.", "Apple 智能现在无法回答。请稍后再试。", "Apple Intelligence は今回答できませんでした。少ししてからもう一度お試しください。", "Apple Intelligence konnte gerade nicht antworten. Versuch es gleich noch einmal.", "Apple Intelligence no pudo responder ahora. Vuelve a intentarlo en un momento.", "Apple Intelligence зараз не може відповісти. Спробуйте трохи згодом."]),
    ("Apple Intelligence doesn't answer in this meeting's language yet.", ["Apple Intelligence nie odpowiada jeszcze w języku tego spotkania.", "Apple 智能暂不支持用此会议的语言回答。", "Apple Intelligence はこの会議の言語にはまだ対応していません。", "Apple Intelligence antwortet noch nicht in der Sprache dieses Meetings.", "Apple Intelligence aún no responde en el idioma de esta reunión.", "Apple Intelligence ще не відповідає мовою цієї зустрічі."]),
    ("Questions wait while this Mac is hot.", ["Pytania czekają, gdy ten Mac jest gorący.", "这台 Mac 过热时暂停提问。", "この Mac が熱い間は質問を待ちます。", "Fragen warten, solange dieser Mac heiß ist.", "Las preguntas esperan mientras este Mac esté caliente.", "Запитання чекають, поки цей Mac гарячий."]),
    ("Questions wait in Low Power Mode.", ["Pytania czekają w trybie niskiego zużycia energii.", "低电量模式下暂停提问。", "低電力モードの間は質問を待ちます。", "Fragen warten im Stromsparmodus.", "Las preguntas esperan en el modo de bajo consumo.", "Запитання чекають у режимі енергозбереження."]),
];

pub(super) const FRENCH: &[(&str, &str)] = &[
    ("Chat with a meeting", "Discuter d’une réunion"),
    (
        "Ask Apple Intelligence about a finished recording. Answers cite its lines, and nothing is saved",
        "Interrogez Apple Intelligence sur un enregistrement terminé. Les réponses citent ses lignes et rien n’est enregistré",
    ),
    (
        "Ask about this meeting",
        "Poser une question sur cette réunion",
    ),
    ("Question", "Question"),
    ("What did we decide?", "Qu’avons-nous décidé ?"),
    ("Ask", "Demander"),
    (
        "Answers come from Apple Intelligence on this Mac and cite the lines they use. Check them against the transcript. Questions and answers aren't saved.",
        "Les réponses viennent d’Apple Intelligence sur ce Mac et citent les lignes utilisées. Vérifiez-les dans la transcription. Les questions et réponses ne sont pas enregistrées.",
    ),
    ("Answering on this Mac…", "Réponse sur ce Mac…"),
    (
        "Sentences left out for citing no line the model read: {}",
        "Phrases omises faute de citer une ligne lue par le modèle : {}",
    ),
    (
        "The meeting doesn't seem to say.",
        "La réunion ne semble pas le dire.",
    ),
    (
        "That needed more of the meeting than Apple Intelligence can read at once. Ask about one part of it.",
        "Il fallait lire plus de la réunion qu’Apple Intelligence ne peut en lire d’un coup. Posez la question sur une partie.",
    ),
    (
        "Apple Intelligence declined to answer that.",
        "Apple Intelligence a refusé de répondre.",
    ),
    (
        "Apple Intelligence couldn't answer now. Try again in a moment.",
        "Apple Intelligence n’a pas pu répondre. Réessayez dans un instant.",
    ),
    (
        "Apple Intelligence doesn't answer in this meeting's language yet.",
        "Apple Intelligence ne répond pas encore dans la langue de cette réunion.",
    ),
    (
        "Questions wait while this Mac is hot.",
        "Les questions attendent tant que ce Mac est chaud.",
    ),
    (
        "Questions wait in Low Power Mode.",
        "Les questions attendent en mode économie d’énergie.",
    ),
];

pub(super) const PORTUGUESE: &[(&str, &str)] = &[
    ("Chat with a meeting", "Conversar sobre uma reunião"),
    (
        "Ask Apple Intelligence about a finished recording. Answers cite its lines, and nothing is saved",
        "Pergunte à Apple Intelligence sobre uma gravação concluída. As respostas citam suas linhas e nada é salvo",
    ),
    ("Ask about this meeting", "Perguntar sobre esta reunião"),
    ("Question", "Pergunta"),
    ("What did we decide?", "O que decidimos?"),
    ("Ask", "Perguntar"),
    (
        "Answers come from Apple Intelligence on this Mac and cite the lines they use. Check them against the transcript. Questions and answers aren't saved.",
        "As respostas vêm da Apple Intelligence neste Mac e citam as linhas que usam. Confira na transcrição. Perguntas e respostas não são salvas.",
    ),
    ("Answering on this Mac…", "Respondendo neste Mac…"),
    (
        "Sentences left out for citing no line the model read: {}",
        "Frases omitidas por não citarem uma linha lida pelo modelo: {}",
    ),
    (
        "The meeting doesn't seem to say.",
        "A reunião não parece dizer isso.",
    ),
    (
        "That needed more of the meeting than Apple Intelligence can read at once. Ask about one part of it.",
        "Isso exigia mais da reunião do que a Apple Intelligence consegue ler de uma vez. Pergunte sobre uma parte.",
    ),
    (
        "Apple Intelligence declined to answer that.",
        "A Apple Intelligence se recusou a responder.",
    ),
    (
        "Apple Intelligence couldn't answer now. Try again in a moment.",
        "A Apple Intelligence não conseguiu responder agora. Tente de novo em instantes.",
    ),
    (
        "Apple Intelligence doesn't answer in this meeting's language yet.",
        "A Apple Intelligence ainda não responde no idioma desta reunião.",
    ),
    (
        "Questions wait while this Mac is hot.",
        "As perguntas esperam enquanto este Mac estiver quente.",
    ),
    (
        "Questions wait in Low Power Mode.",
        "As perguntas esperam no Modo de Pouca Energia.",
    ),
];

pub(super) const RUSSIAN: &[(&str, &str)] = &[
    ("Chat with a meeting", "Чат о встрече"),
    (
        "Ask Apple Intelligence about a finished recording. Answers cite its lines, and nothing is saved",
        "Спрашивайте Apple Intelligence о завершённой записи. Ответы цитируют её строки, и ничего не сохраняется",
    ),
    ("Ask about this meeting", "Спросить об этой встрече"),
    ("Question", "Вопрос"),
    ("What did we decide?", "Что мы решили?"),
    ("Ask", "Спросить"),
    (
        "Answers come from Apple Intelligence on this Mac and cite the lines they use. Check them against the transcript. Questions and answers aren't saved.",
        "Ответы даёт Apple Intelligence на этом Mac, ссылаясь на использованные строки. Сверяйте их с расшифровкой. Вопросы и ответы не сохраняются.",
    ),
    ("Answering on this Mac…", "Ответ на этом Mac…"),
    (
        "Sentences left out for citing no line the model read: {}",
        "Пропущено предложений без ссылки на прочитанную моделью строку: {}",
    ),
    (
        "The meeting doesn't seem to say.",
        "Похоже, на встрече об этом не говорили.",
    ),
    (
        "That needed more of the meeting than Apple Intelligence can read at once. Ask about one part of it.",
        "Для этого нужно больше встречи, чем Apple Intelligence может прочитать за раз. Спросите об одной её части.",
    ),
    (
        "Apple Intelligence declined to answer that.",
        "Apple Intelligence отказалась отвечать.",
    ),
    (
        "Apple Intelligence couldn't answer now. Try again in a moment.",
        "Apple Intelligence сейчас не может ответить. Попробуйте чуть позже.",
    ),
    (
        "Apple Intelligence doesn't answer in this meeting's language yet.",
        "Apple Intelligence пока не отвечает на языке этой встречи.",
    ),
    (
        "Questions wait while this Mac is hot.",
        "Вопросы ждут, пока этот Mac горячий.",
    ),
    (
        "Questions wait in Low Power Mode.",
        "Вопросы ждут в режиме энергосбережения.",
    ),
];

pub(super) const HUNGARIAN: &[(&str, &str)] = &[
    ("Chat with a meeting", "Beszélgetés egy megbeszélésről"),
    (
        "Ask Apple Intelligence about a finished recording. Answers cite its lines, and nothing is saved",
        "Kérdezd az Apple Intelligence-t egy befejezett felvételről. A válaszok idézik a sorait, és semmi sem mentődik",
    ),
    ("Ask about this meeting", "Kérdezz erről a megbeszélésről"),
    ("Question", "Kérdés"),
    ("What did we decide?", "Mit döntöttünk?"),
    ("Ask", "Kérdezés"),
    (
        "Answers come from Apple Intelligence on this Mac and cite the lines they use. Check them against the transcript. Questions and answers aren't saved.",
        "A válaszokat az Apple Intelligence adja ezen a Macen, és idézi a felhasznált sorokat. Ellenőrizd őket az átiratban. A kérdések és válaszok nem mentődnek.",
    ),
    ("Answering on this Mac…", "Válasz ezen a Macen…"),
    (
        "Sentences left out for citing no line the model read: {}",
        "Kihagyott mondatok, mert nem idéztek a modell által olvasott sort: {}",
    ),
    (
        "The meeting doesn't seem to say.",
        "Úgy tűnik, a megbeszélés erről nem szól.",
    ),
    (
        "That needed more of the meeting than Apple Intelligence can read at once. Ask about one part of it.",
        "Ehhez több kellett a megbeszélésből, mint amennyit az Apple Intelligence egyszerre el tud olvasni. Kérdezz egy részéről.",
    ),
    (
        "Apple Intelligence declined to answer that.",
        "Az Apple Intelligence nem válaszolt erre.",
    ),
    (
        "Apple Intelligence couldn't answer now. Try again in a moment.",
        "Az Apple Intelligence most nem tudott válaszolni. Próbáld újra egy kicsit később.",
    ),
    (
        "Apple Intelligence doesn't answer in this meeting's language yet.",
        "Az Apple Intelligence még nem válaszol ennek a megbeszélésnek a nyelvén.",
    ),
    (
        "Questions wait while this Mac is hot.",
        "A kérdések várnak, amíg ez a Mac forró.",
    ),
    (
        "Questions wait in Low Power Mode.",
        "A kérdések várnak alacsony fogyasztású módban.",
    ),
];

pub(super) const TURKISH: &[(&str, &str)] = &[
    ("Chat with a meeting", "Bir toplantı hakkında sohbet"),
    (
        "Ask Apple Intelligence about a finished recording. Answers cite its lines, and nothing is saved",
        "Biten bir kayıt hakkında Apple Intelligence'a sorun. Yanıtlar satırlarını alıntılar ve hiçbir şey kaydedilmez",
    ),
    ("Ask about this meeting", "Bu toplantı hakkında sor"),
    ("Question", "Soru"),
    ("What did we decide?", "Ne karar verdik?"),
    ("Ask", "Sor"),
    (
        "Answers come from Apple Intelligence on this Mac and cite the lines they use. Check them against the transcript. Questions and answers aren't saved.",
        "Yanıtlar bu Mac'teki Apple Intelligence'tan gelir ve kullandıkları satırları alıntılar. Bunları dökümle karşılaştırın. Sorular ve yanıtlar kaydedilmez.",
    ),
    ("Answering on this Mac…", "Bu Mac'te yanıtlanıyor…"),
    (
        "Sentences left out for citing no line the model read: {}",
        "Modelin okuduğu bir satırı alıntılamadığı için çıkarılan cümleler: {}",
    ),
    (
        "The meeting doesn't seem to say.",
        "Toplantıda bundan söz edilmemiş gibi görünüyor.",
    ),
    (
        "That needed more of the meeting than Apple Intelligence can read at once. Ask about one part of it.",
        "Bu, Apple Intelligence'ın bir kerede okuyabileceğinden fazlasını gerektirdi. Toplantının bir bölümü hakkında sorun.",
    ),
    (
        "Apple Intelligence declined to answer that.",
        "Apple Intelligence bunu yanıtlamayı reddetti.",
    ),
    (
        "Apple Intelligence couldn't answer now. Try again in a moment.",
        "Apple Intelligence şu anda yanıt veremedi. Biraz sonra yeniden deneyin.",
    ),
    (
        "Apple Intelligence doesn't answer in this meeting's language yet.",
        "Apple Intelligence bu toplantının dilinde henüz yanıt vermiyor.",
    ),
    (
        "Questions wait while this Mac is hot.",
        "Bu Mac ısındığında sorular bekler.",
    ),
    (
        "Questions wait in Low Power Mode.",
        "Düşük Güç Modu'nda sorular bekler.",
    ),
];
