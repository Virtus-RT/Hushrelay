//! Labs › Summary templates strings: the Labs card, the presets' names and
//! lines, the Template menu, and Meetings › Settings' default template and
//! saved prompts (macOS).
//!
//! Not yet reviewed by native speakers, like their neighbouring tables.

/// Columns: Polish, Chinese (Simplified), Japanese, German, Spanish, Ukrainian.
#[rustfmt::skip]
pub(super) const TRANSLATIONS: &[(&str, [&str; 6])] = &[
    ("Summary templates", ["Szablony podsumowań", "总结模板", "要約テンプレート", "Zusammenfassungsvorlagen", "Plantillas de resumen", "Шаблони підсумків"]),
    ("Summarize meetings as a stand-up, interview, lecture, sales call and more, or with a prompt you saved", ["Podsumowuj spotkania jako daily, rozmowę kwalifikacyjną, wykład, rozmowę sprzedażową i nie tylko albo zapisanym poleceniem", "将会议总结为站会、面试、讲座、销售电话等，或使用你存储的提示", "会議をスタンドアップ、面接、講義、営業電話などとして、または保存したプロンプトで要約します", "Fasse Meetings als Stand-up, Interview, Vorlesung, Verkaufsgespräch und mehr zusammen oder mit einem gespeicherten Prompt", "Resume reuniones como stand-up, entrevista, clase, llamada de ventas y más, o con un prompt que guardaste", "Підсумовуйте зустрічі як стендап, співбесіду, лекцію, продажний дзвінок тощо або збереженим запитом"]),
    ("One-on-one", ["Rozmowa jeden na jeden", "一对一", "1on1", "Einzelgespräch", "Uno a uno", "Зустріч віч-на-віч"]),
    ("Stand-up", ["Daily", "站会", "スタンドアップ", "Stand-up", "Stand-up", "Стендап"]),
    ("Interview", ["Rozmowa kwalifikacyjna", "面试", "面接", "Vorstellungsgespräch", "Entrevista", "Співбесіда"]),
    ("Lecture", ["Wykład", "讲座", "講義", "Vorlesung", "Clase", "Лекція"]),
    ("Sales call", ["Rozmowa sprzedażowa", "销售电话", "営業電話", "Verkaufsgespräch", "Llamada de ventas", "Продажний дзвінок"]),
    ("Brainstorm", ["Burza mózgów", "头脑风暴", "ブレインストーミング", "Brainstorming", "Lluvia de ideas", "Мозковий штурм"]),
    ("What was discussed, decided and agreed", ["Co omówiono, postanowiono i uzgodniono", "讨论了什么、决定了什么、约定了什么", "話し合ったこと、決めたこと、合意したこと", "Was besprochen, entschieden und vereinbart wurde", "Lo que se habló, decidió y acordó", "Що обговорили, вирішили й узгодили"]),
    ("Feedback, concerns and what each person agreed to", ["Opinie, obawy i to, na co zgodziła się każda osoba", "反馈、顾虑，以及每个人同意做的事", "フィードバック、懸念、それぞれが引き受けたこと", "Feedback, Bedenken und was jede Person zugesagt hat", "Comentarios, inquietudes y lo que acordó cada persona", "Відгуки, побоювання і те, що погодила кожна людина"]),
    ("Progress, plans and anything blocking someone", ["Postępy, plany i wszystko, co kogoś blokuje", "进展、计划，以及阻碍工作的问题", "進捗、予定、誰かの妨げになっていること", "Fortschritt, Pläne und alles, was jemanden blockiert", "Avances, planes y lo que bloquea a alguien", "Прогрес, плани й усе, що когось блокує"]),
    ("The candidate's answers, strengths and concerns", ["Odpowiedzi kandydata, mocne strony i obawy", "候选人的回答、优势和顾虑", "候補者の回答、強み、懸念点", "Antworten, Stärken und Bedenken zum Kandidaten", "Las respuestas, fortalezas e inquietudes del candidato", "Відповіді кандидата, сильні сторони й побоювання"]),
    ("The main ideas, terms and examples explained", ["Główne idee, pojęcia i omówione przykłady", "讲解的主要观点、术语和示例", "説明された主な考え、用語、例", "Die erklärten Hauptideen, Begriffe und Beispiele", "Las ideas principales, términos y ejemplos explicados", "Головні ідеї, терміни й пояснені приклади"]),
    ("The customer's needs, objections, pricing and follow-ups", ["Potrzeby klienta, zastrzeżenia, ceny i dalsze kroki", "客户的需求、异议、价格和后续跟进", "顧客のニーズ、異論、価格、フォローアップ", "Bedarf, Einwände, Preise und Folgeschritte des Kunden", "Las necesidades, objeciones, precios y seguimientos del cliente", "Потреби клієнта, заперечення, ціни й подальші кроки"]),
    ("The ideas raised, how they were judged and which were kept", ["Zgłoszone pomysły, ich ocena i te, które zostały", "提出的想法、如何评价，以及保留了哪些", "出たアイデア、その評価、残したもの", "Die genannten Ideen, ihre Bewertung und welche blieben", "Las ideas planteadas, cómo se valoraron y cuáles se quedaron", "Висловлені ідеї, як їх оцінили і які залишили"]),
    ("Template", ["Szablon", "模板", "テンプレート", "Vorlage", "Plantilla", "Шаблон"]),
    ("Default template", ["Domyślny szablon", "默认模板", "デフォルトのテンプレート", "Standardvorlage", "Plantilla predeterminada", "Типовий шаблон"]),
    ("Summaries written after a meeting use it", ["Używają go podsumowania pisane po spotkaniu", "会议结束后撰写的总结会使用它", "会議後に書かれる要約で使われます", "Zusammenfassungen nach einem Meeting nutzen sie", "Los resúmenes escritos tras una reunión la usan", "Його використовують підсумки після зустрічі"]),
    ("Prompt name", ["Nazwa polecenia", "提示名称", "プロンプト名", "Name des Prompts", "Nombre del prompt", "Назва запиту"]),
    ("Saved prompt", ["Zapisane polecenie", "已存提示", "保存したプロンプト", "Gespeicherter Prompt", "Prompt guardado", "Збережений запит"]),
    ("What should the summary cover?", ["Co ma obejmować podsumowanie?", "总结应包含什么？", "要約に何を含めますか？", "Was soll die Zusammenfassung abdecken?", "¿Qué debe cubrir el resumen?", "Що має охоплювати підсумок?"]),
    ("Save prompt", ["Zapisz polecenie", "存储提示", "プロンプトを保存", "Prompt speichern", "Guardar prompt", "Зберегти запит"]),
];

pub(super) const FRENCH: &[(&str, &str)] = &[
    ("Summary templates", "Modèles de résumé"),
    (
        "Summarize meetings as a stand-up, interview, lecture, sales call and more, or with a prompt you saved",
        "Résumez les réunions comme un point quotidien, un entretien, un cours, un appel commercial et plus, ou avec une consigne enregistrée",
    ),
    ("One-on-one", "Tête-à-tête"),
    ("Stand-up", "Point quotidien"),
    ("Interview", "Entretien"),
    ("Lecture", "Cours"),
    ("Sales call", "Appel commercial"),
    ("Brainstorm", "Remue-méninges"),
    (
        "What was discussed, decided and agreed",
        "Ce qui a été discuté, décidé et convenu",
    ),
    (
        "Feedback, concerns and what each person agreed to",
        "Retours, préoccupations et engagements de chacun",
    ),
    (
        "Progress, plans and anything blocking someone",
        "Avancées, projets et blocages",
    ),
    (
        "The candidate's answers, strengths and concerns",
        "Réponses, points forts et réserves sur le candidat",
    ),
    (
        "The main ideas, terms and examples explained",
        "Les idées, termes et exemples expliqués",
    ),
    (
        "The customer's needs, objections, pricing and follow-ups",
        "Besoins, objections, prix et suites du client",
    ),
    (
        "The ideas raised, how they were judged and which were kept",
        "Les idées proposées, leur évaluation et celles retenues",
    ),
    ("Template", "Modèle"),
    ("Default template", "Modèle par défaut"),
    (
        "Summaries written after a meeting use it",
        "Les résumés écrits après une réunion l’utilisent",
    ),
    ("Prompt name", "Nom de la consigne"),
    ("Saved prompt", "Consigne enregistrée"),
    (
        "What should the summary cover?",
        "Que doit couvrir le résumé ?",
    ),
    ("Save prompt", "Enregistrer la consigne"),
];

pub(super) const PORTUGUESE: &[(&str, &str)] = &[
    ("Summary templates", "Modelos de resumo"),
    (
        "Summarize meetings as a stand-up, interview, lecture, sales call and more, or with a prompt you saved",
        "Resuma reuniões como stand-up, entrevista, aula, ligação de vendas e mais, ou com um prompt salvo",
    ),
    ("One-on-one", "Um a um"),
    ("Stand-up", "Stand-up"),
    ("Interview", "Entrevista"),
    ("Lecture", "Aula"),
    ("Sales call", "Ligação de vendas"),
    ("Brainstorm", "Brainstorming"),
    (
        "What was discussed, decided and agreed",
        "O que foi discutido, decidido e combinado",
    ),
    (
        "Feedback, concerns and what each person agreed to",
        "Feedback, preocupações e o que cada pessoa assumiu",
    ),
    (
        "Progress, plans and anything blocking someone",
        "Progresso, planos e o que bloqueia alguém",
    ),
    (
        "The candidate's answers, strengths and concerns",
        "Respostas, pontos fortes e preocupações sobre o candidato",
    ),
    (
        "The main ideas, terms and examples explained",
        "As principais ideias, termos e exemplos explicados",
    ),
    (
        "The customer's needs, objections, pricing and follow-ups",
        "Necessidades, objeções, preços e próximos passos do cliente",
    ),
    (
        "The ideas raised, how they were judged and which were kept",
        "As ideias levantadas, como foram avaliadas e quais ficaram",
    ),
    ("Template", "Modelo"),
    ("Default template", "Modelo padrão"),
    (
        "Summaries written after a meeting use it",
        "Os resumos escritos após uma reunião o usam",
    ),
    ("Prompt name", "Nome do prompt"),
    ("Saved prompt", "Prompt salvo"),
    (
        "What should the summary cover?",
        "O que o resumo deve cobrir?",
    ),
    ("Save prompt", "Salvar prompt"),
];

pub(super) const RUSSIAN: &[(&str, &str)] = &[
    ("Summary templates", "Шаблоны итогов"),
    (
        "Summarize meetings as a stand-up, interview, lecture, sales call and more, or with a prompt you saved",
        "Подводите итоги встреч как стендапа, собеседования, лекции, звонка продаж и не только или сохранённым запросом",
    ),
    ("One-on-one", "Встреча один на один"),
    ("Stand-up", "Стендап"),
    ("Interview", "Собеседование"),
    ("Lecture", "Лекция"),
    ("Sales call", "Звонок продаж"),
    ("Brainstorm", "Мозговой штурм"),
    (
        "What was discussed, decided and agreed",
        "Что обсудили, решили и согласовали",
    ),
    (
        "Feedback, concerns and what each person agreed to",
        "Отзывы, опасения и что взял на себя каждый",
    ),
    (
        "Progress, plans and anything blocking someone",
        "Прогресс, планы и всё, что кому-то мешает",
    ),
    (
        "The candidate's answers, strengths and concerns",
        "Ответы кандидата, сильные стороны и опасения",
    ),
    (
        "The main ideas, terms and examples explained",
        "Главные идеи, термины и разобранные примеры",
    ),
    (
        "The customer's needs, objections, pricing and follow-ups",
        "Потребности клиента, возражения, цены и дальнейшие шаги",
    ),
    (
        "The ideas raised, how they were judged and which were kept",
        "Предложенные идеи, их оценка и что оставили",
    ),
    ("Template", "Шаблон"),
    ("Default template", "Шаблон по умолчанию"),
    (
        "Summaries written after a meeting use it",
        "Его используют итоги после встречи",
    ),
    ("Prompt name", "Название запроса"),
    ("Saved prompt", "Сохранённый запрос"),
    (
        "What should the summary cover?",
        "Что должны охватывать итоги?",
    ),
    ("Save prompt", "Сохранить запрос"),
];

pub(super) const HUNGARIAN: &[(&str, &str)] = &[
    ("Summary templates", "Összefoglaló-sablonok"),
    (
        "Summarize meetings as a stand-up, interview, lecture, sales call and more, or with a prompt you saved",
        "Foglald össze a megbeszéléseket napi egyeztetésként, interjúként, előadásként, értékesítési hívásként és másként, vagy egy mentett utasítással",
    ),
    ("One-on-one", "Négyszemközti"),
    ("Stand-up", "Napi egyeztetés"),
    ("Interview", "Interjú"),
    ("Lecture", "Előadás"),
    ("Sales call", "Értékesítési hívás"),
    ("Brainstorm", "Ötletelés"),
    (
        "What was discussed, decided and agreed",
        "Miről beszéltek, mit döntöttek és miben egyeztek meg",
    ),
    (
        "Feedback, concerns and what each person agreed to",
        "Visszajelzések, aggályok és mit vállalt mindenki",
    ),
    (
        "Progress, plans and anything blocking someone",
        "Haladás, tervek és ami valakit akadályoz",
    ),
    (
        "The candidate's answers, strengths and concerns",
        "A jelölt válaszai, erősségei és az aggályok",
    ),
    (
        "The main ideas, terms and examples explained",
        "A fő gondolatok, fogalmak és elmagyarázott példák",
    ),
    (
        "The customer's needs, objections, pricing and follow-ups",
        "Az ügyfél igényei, kifogásai, árak és következő lépések",
    ),
    (
        "The ideas raised, how they were judged and which were kept",
        "A felvetett ötletek, értékelésük és amelyek maradtak",
    ),
    ("Template", "Sablon"),
    ("Default template", "Alapértelmezett sablon"),
    (
        "Summaries written after a meeting use it",
        "A megbeszélés után írt összefoglalók ezt használják",
    ),
    ("Prompt name", "Utasítás neve"),
    ("Saved prompt", "Mentett utasítás"),
    (
        "What should the summary cover?",
        "Mire térjen ki az összefoglaló?",
    ),
    ("Save prompt", "Utasítás mentése"),
];

pub(super) const TURKISH: &[(&str, &str)] = &[
    ("Summary templates", "Özet şablonları"),
    (
        "Summarize meetings as a stand-up, interview, lecture, sales call and more, or with a prompt you saved",
        "Toplantıları günlük toplantı, mülakat, ders, satış görüşmesi ve daha fazlası olarak ya da kaydettiğiniz bir istemle özetleyin",
    ),
    ("One-on-one", "Bire bir"),
    ("Stand-up", "Günlük toplantı"),
    ("Interview", "Mülakat"),
    ("Lecture", "Ders"),
    ("Sales call", "Satış görüşmesi"),
    ("Brainstorm", "Beyin fırtınası"),
    (
        "What was discussed, decided and agreed",
        "Neler konuşuldu, karar verildi ve kararlaştırıldı",
    ),
    (
        "Feedback, concerns and what each person agreed to",
        "Geri bildirimler, endişeler ve herkesin üstlendikleri",
    ),
    (
        "Progress, plans and anything blocking someone",
        "İlerleme, planlar ve birini engelleyen her şey",
    ),
    (
        "The candidate's answers, strengths and concerns",
        "Adayın yanıtları, güçlü yanları ve endişeler",
    ),
    (
        "The main ideas, terms and examples explained",
        "Anlatılan ana fikirler, terimler ve örnekler",
    ),
    (
        "The customer's needs, objections, pricing and follow-ups",
        "Müşterinin ihtiyaçları, itirazları, fiyatlar ve takip adımları",
    ),
    (
        "The ideas raised, how they were judged and which were kept",
        "Ortaya atılan fikirler, nasıl değerlendirildikleri ve hangilerinin kaldığı",
    ),
    ("Template", "Şablon"),
    ("Default template", "Varsayılan şablon"),
    (
        "Summaries written after a meeting use it",
        "Toplantıdan sonra yazılan özetler bunu kullanır",
    ),
    ("Prompt name", "İstem adı"),
    ("Saved prompt", "Kayıtlı istem"),
    ("What should the summary cover?", "Özet neleri kapsamalı?"),
    ("Save prompt", "İstemi kaydet"),
];
