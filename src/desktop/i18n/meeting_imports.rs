//! Labs › More ways to import meetings and Labs › Decisions and next steps
//! strings: the Labs cards, the Meetings pane's Import… and Open meeting
//! file… with the meeting file's review card, and a meeting's decisions and
//! next steps.
//!
//! Not yet reviewed by native speakers, like their neighbouring tables.

/// Columns: Polish, Chinese (Simplified), Japanese, German, Spanish, Ukrainian.
#[rustfmt::skip]
pub(super) const TRANSLATIONS: &[(&str, [&str; 6])] = &[
    ("More ways to import meetings", ["Więcej sposobów importu spotkań", "更多导入会议的方式", "会議を読み込むその他の方法", "Weitere Wege, Besprechungen zu importieren", "Más formas de importar reuniones", "Більше способів імпортувати зустрічі"]),
    ("Import video and several files at once, drop files on Meetings, and open meeting files from another Hushrelay", ["Importuj wideo i kilka plików naraz, upuszczaj pliki na Spotkania i otwieraj pliki spotkań z innego Hushrelay", "一次导入视频和多个文件，把文件拖到“会议”上，并打开另一个 Hushrelay 的会议文件", "動画や複数のファイルを一度に読み込み、ファイルを「会議」にドロップし、別の Hushrelay の会議ファイルを開きます", "Importiere Videos und mehrere Dateien auf einmal, lege Dateien auf Besprechungen ab und öffne Besprechungsdateien aus einem anderen Hushrelay", "Importa vídeos y varios archivos a la vez, suelta archivos en Reuniones y abre archivos de reunión de otro Hushrelay", "Імпортуйте відео й кілька файлів одразу, перетягуйте файли на Зустрічі та відкривайте файли зустрічей з іншого Hushrelay"]),
    ("Decisions and next steps", ["Decyzje i kolejne kroki", "决定和后续步骤", "決定事項と次のステップ", "Entscheidungen und nächste Schritte", "Decisiones y próximos pasos", "Рішення та наступні кроки"]),
    ("Meeting notes also list the decisions made and the next steps agreed, written on this Mac", ["Notatki ze spotkania wymieniają też podjęte decyzje i uzgodnione kolejne kroki, napisane na tym Macu", "会议笔记还会列出做出的决定和商定的后续步骤，在这台 Mac 上写成", "会議メモに、決まったことと合意した次のステップも載せます。この Mac で書かれます", "Besprechungsnotizen listen auch getroffene Entscheidungen und vereinbarte nächste Schritte auf, geschrieben auf diesem Mac", "Las notas de la reunión también enumeran las decisiones tomadas y los próximos pasos acordados, escritas en este Mac", "Нотатки зустрічі також перелічують ухвалені рішення й узгоджені наступні кроки, написані на цьому Mac"]),
    ("Open meeting file…", ["Otwórz plik spotkania…", "打开会议文件…", "会議ファイルを開く…", "Besprechungsdatei öffnen…", "Abrir archivo de reunión…", "Відкрити файл зустрічі…"]),
    ("Import audio or video", ["Importuj dźwięk lub wideo", "导入音频或视频", "音声または動画を読み込む", "Audio oder Video importieren", "Importar audio o vídeo", "Імпортувати аудіо чи відео"]),
    ("Audio and video files", ["Pliki audio i wideo", "音频和视频文件", "音声ファイルと動画ファイル", "Audio- und Videodateien", "Archivos de audio y vídeo", "Аудіо- та відеофайли"]),
    ("Open meeting file", ["Otwórz plik spotkania", "打开会议文件", "会議ファイルを開く", "Besprechungsdatei öffnen", "Abrir archivo de reunión", "Відкрити файл зустрічі"]),
    ("Hushrelay meeting files", ["Pliki spotkań Hushrelay", "Hushrelay 会议文件", "Hushrelay の会議ファイル", "Hushrelay-Besprechungsdateien", "Archivos de reunión de Hushrelay", "Файли зустрічей Hushrelay"]),
    ("Hushrelay can't import {}. Choose audio, video, or meeting files.", ["Hushrelay nie może zaimportować {}. Wybierz pliki audio, wideo lub pliki spotkań.", "Hushrelay 无法导入 {}。请选择音频、视频或会议文件。", "Hushrelay は {} を読み込めません。音声、動画、または会議ファイルを選んでください。", "Hushrelay kann {} nicht importieren. Wähle Audio-, Video- oder Besprechungsdateien.", "Hushrelay no puede importar {}. Elige archivos de audio, vídeo o de reunión.", "Hushrelay не може імпортувати {}. Виберіть аудіо, відео або файли зустрічей."]),
    ("Imported meeting", ["Zaimportowane spotkanie", "导入的会议", "読み込んだ会議", "Importierte Besprechung", "Reunión importada", "Імпортована зустріч"]),
    ("1 line", ["1 wiersz", "1 行", "1 行", "1 Zeile", "1 línea", "1 рядок"]),
    ("{} lines", ["Wiersze: {}", "{} 行", "{} 行", "{} Zeilen", "{} líneas", "Рядків: {}"]),
    ("Decisions", ["Decyzje", "决定", "決定事項", "Entscheidungen", "Decisiones", "Рішення"]),
    ("Next steps", ["Kolejne kroki", "后续步骤", "次のステップ", "Nächste Schritte", "Próximos pasos", "Наступні кроки"]),
    ("The file holds a transcript and summary, unencrypted. Nothing changes until Add.", ["Plik zawiera transkrypcję i podsumowanie, bez szyfrowania. Nic się nie zmieni, dopóki nie klikniesz Dodaj.", "该文件包含未加密的转录和摘要。点按“添加”之前不会有任何更改。", "このファイルには暗号化されていない文字起こしと要約が含まれます。「追加」するまで何も変わりません。", "Die Datei enthält ein Transkript und eine Zusammenfassung, unverschlüsselt. Bis Hinzufügen ändert sich nichts.", "El archivo contiene una transcripción y un resumen sin cifrar. Nada cambia hasta que pulses Añadir.", "Файл містить транскрипцію та підсумок без шифрування. Нічого не зміниться, доки ви не натиснете Додати."]),
    ("Already here: this Mac recorded this meeting, so it is kept.", ["Już jest: ten Mac nagrał to spotkanie, więc zostaje.", "已存在：这台 Mac 录制了这个会议，因此保留它。", "すでにあります：この Mac で録音した会議なので、そのまま残します。", "Schon vorhanden: Dieser Mac hat die Besprechung aufgenommen, sie bleibt.", "Ya está aquí: este Mac grabó esta reunión, así que se conserva.", "Уже є: цей Mac записав цю зустріч, тож вона лишається."]),
    ("Keep mine", ["Zachowaj moją", "保留我的", "自分のものを残す", "Meine behalten", "Conservar la mía", "Залишити мою"]),
    ("Hide", ["Ukryj", "隐藏", "隠す", "Ausblenden", "Ocultar", "Сховати"]),
    ("Already here · kept yours", ["Już jest · zachowano twoją", "已存在 · 已保留你的", "すでにあります · あなたのものを残しました", "Schon vorhanden · deine bleibt", "Ya está aquí · se conservó la tuya", "Уже є · вашу збережено"]),
    ("Added “{}”", ["Dodano „{}”", "已添加“{}”", "「{}」を追加しました", "„{}“ hinzugefügt", "Se añadió «{}»", "Додано «{}»"]),
    ("summary by {}", ["podsumowanie: {}", "摘要由 {} 撰写", "要約：{}", "Zusammenfassung von {}", "resumen de {}", "підсумок від {}"]),
    ("{} more waiting to import", ["Czeka na import jeszcze: {}", "还有 {} 个等待导入", "あと {} 件が読み込み待ち", "{} weitere warten auf den Import", "{} más esperando para importarse", "Ще очікують імпорту: {}"]),
    ("Already here: you added this meeting from a file before. Replace swaps the whole meeting for this file's, and edits made here to its transcript are lost.", ["Już jest: dodano to spotkanie wcześniej z pliku. Zastąp wymienia całe spotkanie na to z pliku, a zmiany wprowadzone tu w transkrypcji przepadną.", "已存在：你之前从文件添加过这个会议。“替换”会用此文件中的会议整体替换它，在这里对其转录所做的修改将丢失。", "すでにあります：以前ファイルからこの会議を追加しています。「置き換える」は会議全体をこのファイルのものと入れ替え、ここで文字起こしに加えた変更は失われます。", "Schon vorhanden: Du hast diese Besprechung früher aus einer Datei hinzugefügt. Ersetzen tauscht die ganze Besprechung gegen die aus dieser Datei; hier am Transkript gemachte Änderungen gehen verloren.", "Ya está aquí: añadiste esta reunión desde un archivo antes. Reemplazar cambia toda la reunión por la de este archivo, y se pierden los cambios hechos aquí en su transcripción.", "Уже є: ви раніше додали цю зустріч із файлу. Замінити підмінює всю зустріч на ту, що у файлі, а зміни, внесені тут у транскрипцію, буде втрачено."]),
];

pub(super) const FRENCH: &[(&str, &str)] = &[
    (
        "More ways to import meetings",
        "Plus de façons d’importer des réunions",
    ),
    (
        "Import video and several files at once, drop files on Meetings, and open meeting files from another Hushrelay",
        "Importez des vidéos et plusieurs fichiers à la fois, déposez des fichiers sur Réunions et ouvrez les fichiers de réunion d’un autre Hushrelay",
    ),
    ("Decisions and next steps", "Décisions et prochaines étapes"),
    (
        "Meeting notes also list the decisions made and the next steps agreed, written on this Mac",
        "Les notes de réunion listent aussi les décisions prises et les prochaines étapes convenues, rédigées sur ce Mac",
    ),
    ("Open meeting file…", "Ouvrir un fichier de réunion…"),
    ("Import audio or video", "Importer de l’audio ou une vidéo"),
    ("Audio and video files", "Fichiers audio et vidéo"),
    ("Open meeting file", "Ouvrir un fichier de réunion"),
    ("Hushrelay meeting files", "Fichiers de réunion Hushrelay"),
    (
        "Hushrelay can't import {}. Choose audio, video, or meeting files.",
        "Hushrelay ne peut pas importer {}. Choisissez des fichiers audio, vidéo ou de réunion.",
    ),
    ("Imported meeting", "Réunion importée"),
    ("1 line", "1 ligne"),
    ("{} lines", "{} lignes"),
    ("Decisions", "Décisions"),
    ("Next steps", "Prochaines étapes"),
    (
        "The file holds a transcript and summary, unencrypted. Nothing changes until Add.",
        "Le fichier contient une transcription et un résumé, non chiffrés. Rien ne change avant Ajouter.",
    ),
    (
        "Already here: this Mac recorded this meeting, so it is kept.",
        "Déjà ici : ce Mac a enregistré cette réunion, elle est conservée.",
    ),
    ("Keep mine", "Garder la mienne"),
    ("Hide", "Masquer"),
    (
        "Already here · kept yours",
        "Déjà ici · votre version est conservée",
    ),
    ("Added “{}”", "« {} » ajoutée"),
    ("summary by {}", "résumé par {}"),
    (
        "{} more waiting to import",
        "{} de plus en attente d’import",
    ),
    (
        "Already here: you added this meeting from a file before. Replace swaps the whole meeting for this file's, and edits made here to its transcript are lost.",
        "Déjà ici : vous avez ajouté cette réunion depuis un fichier auparavant. Remplacer échange toute la réunion contre celle de ce fichier, et les modifications faites ici à sa transcription sont perdues.",
    ),
];

pub(super) const PORTUGUESE: &[(&str, &str)] = &[
    (
        "More ways to import meetings",
        "Mais formas de importar reuniões",
    ),
    (
        "Import video and several files at once, drop files on Meetings, and open meeting files from another Hushrelay",
        "Importe vídeos e vários arquivos de uma vez, solte arquivos em Reuniões e abra arquivos de reunião de outro Hushrelay",
    ),
    ("Decisions and next steps", "Decisões e próximos passos"),
    (
        "Meeting notes also list the decisions made and the next steps agreed, written on this Mac",
        "As notas da reunião também listam as decisões tomadas e os próximos passos combinados, escritas neste Mac",
    ),
    ("Open meeting file…", "Abrir arquivo de reunião…"),
    ("Import audio or video", "Importar áudio ou vídeo"),
    ("Audio and video files", "Arquivos de áudio e vídeo"),
    ("Open meeting file", "Abrir arquivo de reunião"),
    (
        "Hushrelay meeting files",
        "Arquivos de reunião do Hushrelay",
    ),
    (
        "Hushrelay can't import {}. Choose audio, video, or meeting files.",
        "O Hushrelay não pode importar {}. Escolha arquivos de áudio, vídeo ou de reunião.",
    ),
    ("Imported meeting", "Reunião importada"),
    ("1 line", "1 linha"),
    ("{} lines", "{} linhas"),
    ("Decisions", "Decisões"),
    ("Next steps", "Próximos passos"),
    (
        "The file holds a transcript and summary, unencrypted. Nothing changes until Add.",
        "O arquivo contém uma transcrição e um resumo, sem criptografia. Nada muda até você tocar em Adicionar.",
    ),
    (
        "Already here: this Mac recorded this meeting, so it is kept.",
        "Já está aqui: este Mac gravou esta reunião, então ela é mantida.",
    ),
    ("Keep mine", "Manter a minha"),
    ("Hide", "Ocultar"),
    (
        "Already here · kept yours",
        "Já está aqui · a sua foi mantida",
    ),
    ("Added “{}”", "“{}” adicionada"),
    ("summary by {}", "resumo por {}"),
    ("{} more waiting to import", "Mais {} aguardando importação"),
    (
        "Already here: you added this meeting from a file before. Replace swaps the whole meeting for this file's, and edits made here to its transcript are lost.",
        "Já está aqui: você adicionou esta reunião de um arquivo antes. Substituir troca a reunião inteira pela deste arquivo, e as edições feitas aqui na transcrição serão perdidas.",
    ),
];

pub(super) const RUSSIAN: &[(&str, &str)] = &[
    (
        "More ways to import meetings",
        "Больше способов импортировать встречи",
    ),
    (
        "Import video and several files at once, drop files on Meetings, and open meeting files from another Hushrelay",
        "Импортируйте видео и несколько файлов сразу, перетаскивайте файлы на «Встречи» и открывайте файлы встреч из другого Hushrelay",
    ),
    ("Decisions and next steps", "Решения и следующие шаги"),
    (
        "Meeting notes also list the decisions made and the next steps agreed, written on this Mac",
        "Заметки встречи также перечисляют принятые решения и согласованные следующие шаги, написанные на этом Mac",
    ),
    ("Open meeting file…", "Открыть файл встречи…"),
    ("Import audio or video", "Импорт аудио или видео"),
    ("Audio and video files", "Аудио- и видеофайлы"),
    ("Open meeting file", "Открыть файл встречи"),
    ("Hushrelay meeting files", "Файлы встреч Hushrelay"),
    (
        "Hushrelay can't import {}. Choose audio, video, or meeting files.",
        "Hushrelay не может импортировать {}. Выберите аудио, видео или файлы встреч.",
    ),
    ("Imported meeting", "Импортированная встреча"),
    ("1 line", "1 строка"),
    ("{} lines", "Строк: {}"),
    ("Decisions", "Решения"),
    ("Next steps", "Следующие шаги"),
    (
        "The file holds a transcript and summary, unencrypted. Nothing changes until Add.",
        "Файл содержит расшифровку и сводку без шифрования. Ничего не изменится, пока вы не нажмёте «Добавить».",
    ),
    (
        "Already here: this Mac recorded this meeting, so it is kept.",
        "Уже есть: этот Mac записал эту встречу, она сохраняется.",
    ),
    ("Keep mine", "Оставить мою"),
    ("Hide", "Скрыть"),
    ("Already here · kept yours", "Уже есть · ваша сохранена"),
    ("Added “{}”", "Добавлено «{}»"),
    ("summary by {}", "сводка от {}"),
    ("{} more waiting to import", "Ещё ждут импорта: {}"),
    (
        "Already here: you added this meeting from a file before. Replace swaps the whole meeting for this file's, and edits made here to its transcript are lost.",
        "Уже есть: вы раньше добавили эту встречу из файла. «Заменить» подменит всю встречу на ту, что в файле, а правки расшифровки, сделанные здесь, будут потеряны.",
    ),
];

pub(super) const HUNGARIAN: &[(&str, &str)] = &[
    (
        "More ways to import meetings",
        "További módok megbeszélések importálására",
    ),
    (
        "Import video and several files at once, drop files on Meetings, and open meeting files from another Hushrelay",
        "Importálj videót és több fájlt egyszerre, húzz fájlokat a Megbeszélésekre, és nyiss meg egy másik Hushrelay megbeszélésfájljait",
    ),
    ("Decisions and next steps", "Döntések és következő lépések"),
    (
        "Meeting notes also list the decisions made and the next steps agreed, written on this Mac",
        "A megbeszélés jegyzetei a meghozott döntéseket és a megbeszélt következő lépéseket is felsorolják, ezen a Macen írva",
    ),
    ("Open meeting file…", "Megbeszélésfájl megnyitása…"),
    ("Import audio or video", "Hang vagy videó importálása"),
    ("Audio and video files", "Hang- és videófájlok"),
    ("Open meeting file", "Megbeszélésfájl megnyitása"),
    ("Hushrelay meeting files", "Hushrelay megbeszélésfájlok"),
    (
        "Hushrelay can't import {}. Choose audio, video, or meeting files.",
        "A Hushrelay nem tudja importálni: {}. Válassz hang-, videó- vagy megbeszélésfájlt.",
    ),
    ("Imported meeting", "Importált megbeszélés"),
    ("1 line", "1 sor"),
    ("{} lines", "{} sor"),
    ("Decisions", "Döntések"),
    ("Next steps", "Következő lépések"),
    (
        "The file holds a transcript and summary, unencrypted. Nothing changes until Add.",
        "A fájl titkosítatlanul tartalmaz egy átiratot és egy összefoglalót. A Hozzáadásig semmi sem változik.",
    ),
    (
        "Already here: this Mac recorded this meeting, so it is kept.",
        "Már itt van: ez a Mac rögzítette ezt a megbeszélést, ezért megmarad.",
    ),
    ("Keep mine", "Az enyém marad"),
    ("Hide", "Elrejtés"),
    (
        "Already here · kept yours",
        "Már itt van · a tiéd megmaradt",
    ),
    ("Added “{}”", "Hozzáadva: „{}”"),
    ("summary by {}", "összefoglaló: {}"),
    ("{} more waiting to import", "Még {} vár importálásra"),
    (
        "Already here: you added this meeting from a file before. Replace swaps the whole meeting for this file's, and edits made here to its transcript are lost.",
        "Már itt van: korábban fájlból adtad hozzá ezt a megbeszélést. A Csere az egész megbeszélést erre a fájlbelire cseréli, és az itt az átiraton végzett módosítások elvesznek.",
    ),
];

pub(super) const TURKISH: &[(&str, &str)] = &[
    (
        "More ways to import meetings",
        "Toplantıları içe aktarmanın başka yolları",
    ),
    (
        "Import video and several files at once, drop files on Meetings, and open meeting files from another Hushrelay",
        "Videoları ve birden çok dosyayı aynı anda içe aktarın, dosyaları Toplantılar'a bırakın ve başka bir Hushrelay'in toplantı dosyalarını açın",
    ),
    ("Decisions and next steps", "Kararlar ve sonraki adımlar"),
    (
        "Meeting notes also list the decisions made and the next steps agreed, written on this Mac",
        "Toplantı notları alınan kararları ve üzerinde anlaşılan sonraki adımları da listeler; bu Mac'te yazılır",
    ),
    ("Open meeting file…", "Toplantı dosyası aç…"),
    ("Import audio or video", "Ses veya video içe aktar"),
    ("Audio and video files", "Ses ve video dosyaları"),
    ("Open meeting file", "Toplantı dosyası aç"),
    ("Hushrelay meeting files", "Hushrelay toplantı dosyaları"),
    (
        "Hushrelay can't import {}. Choose audio, video, or meeting files.",
        "Hushrelay {} dosyasını içe aktaramıyor. Ses, video veya toplantı dosyaları seçin.",
    ),
    ("Imported meeting", "İçe aktarılan toplantı"),
    ("1 line", "1 satır"),
    ("{} lines", "{} satır"),
    ("Decisions", "Kararlar"),
    ("Next steps", "Sonraki adımlar"),
    (
        "The file holds a transcript and summary, unencrypted. Nothing changes until Add.",
        "Dosya şifrelenmemiş bir döküm ve özet içerir. Ekle'ye basana kadar hiçbir şey değişmez.",
    ),
    (
        "Already here: this Mac recorded this meeting, so it is kept.",
        "Zaten burada: bu toplantıyı bu Mac kaydetti, korunur.",
    ),
    ("Keep mine", "Benimkini tut"),
    ("Hide", "Gizle"),
    (
        "Already here · kept yours",
        "Zaten burada · sizinki korundu",
    ),
    ("Added “{}”", "“{}” eklendi"),
    ("summary by {}", "özet: {}"),
    (
        "{} more waiting to import",
        "İçe aktarılmayı bekleyen {} dosya daha",
    ),
    (
        "Already here: you added this meeting from a file before. Replace swaps the whole meeting for this file's, and edits made here to its transcript are lost.",
        "Zaten burada: bu toplantıyı daha önce bir dosyadan eklediniz. Değiştir, toplantının tamamını bu dosyadakiyle değiştirir ve burada dökümünde yapılan düzenlemeler kaybolur.",
    ),
];
