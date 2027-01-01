-- What the mod writes on the screen, in the languages the game has. The key is the English text; a missing one is said in
-- English. Words the game has itself (controller, player, enemies, confirm...) are the game's own in each language.
-- The names of the characters are not here: the game gives them, as each language writes them.
local T = { langs = { "arAE", "deDE", "esES", "esMX", "frFR", "itIT", "jaJP", "koKR", "plPL", "ptBR", "ruRU", "zhCN", "zhTW" } }
T.words = {
    ["Split screen"] = { "الشاشة المقسمة", "Geteilter Bildschirm", "Pantalla dividida", "Pantalla dividida", "Écran partagé", "Schermo condiviso",
        "画面分割", "화면 분할", "Podzielony ekran", "Tela dividida", "Разделённый экран", "分屏", "分割畫面" },
    ["Player"] = { "اللاعب", "Spieler", "Jugador", "Jugador", "Joueur", "Giocatore", "プレイヤー", "플레이어", "Gracz", "Jogador", "Игрок", "玩家", "玩家" },
    -- who joins, and with what
    ["Add player 2"] = { "إضافة اللاعب 2", "Spieler 2 hinzufügen", "Añadir al jugador 2", "Agregar al jugador 2", "Ajouter le joueur 2", "Aggiungi giocatore 2",
        "プレイヤー2を追加", "플레이어 2 추가", "Dodaj gracza 2", "Adicionar jogador 2", "Добавить игрока 2", "添加玩家 2", "新增玩家 2" },
    ["Remove player 2"] = { "إزالة اللاعب 2", "Spieler 2 entfernen", "Quitar al jugador 2", "Quitar al jugador 2", "Retirer le joueur 2", "Rimuovi giocatore 2",
        "プレイヤー2を外す", "플레이어 2 내보내기", "Usuń gracza 2", "Remover jogador 2", "Убрать игрока 2", "移除玩家 2", "移除玩家 2" },
    ["Bring player 2 here"] = { "إحضار اللاعب 2 إلى هنا", "Spieler 2 hierher holen", "Traer aquí al jugador 2", "Traer aquí al jugador 2", "Faire venir le joueur 2", "Porta qui il giocatore 2",
        "プレイヤー2を呼び寄せる", "플레이어 2 데려오기", "Sprowadź gracza 2", "Trazer jogador 2 até aqui", "Позвать игрока 2 к себе", "把玩家 2 带到这里", "把玩家 2 帶到這裡" },
    ["Go to player 1"] = { "الذهاب إلى اللاعب 1", "Zu Spieler 1", "Ir con el jugador 1", "Ir con el jugador 1", "Rejoindre le joueur 1", "Vai dal giocatore 1",
        "プレイヤー1のところへ行く", "플레이어 1에게 가기", "Do gracza 1", "Ir até o jogador 1", "К игроку 1", "前往玩家 1 身边", "前往玩家 1 身邊" },
    ["Leave"] = { "مغادرة", "Verlassen", "Salir", "Salir", "Quitter", "Esci", "退出する", "나가기", "Wyjdź", "Sair", "Выйти", "离开", "離開" },
    ["needs a controller"] = { "يلزم توصيل وحدة تحكم", "Controller erforderlich", "Se necesita un mando", "Se necesita un control", "Manette requise", "Serve un controller",
        "コントローラーが必要です", "컨트롤러 필요", "Wymagany kontroler", "Precisa de um controle", "Нужен геймпад", "需要控制器", "需要控制器" },
    ["Player 1 controller"] = { "وحدة تحكم اللاعب 1", "Controller von Spieler 1", "Mando del jugador 1", "Control del jugador 1", "Manette du joueur 1", "Controller del giocatore 1",
        "プレイヤー1のコントローラー", "플레이어 1 컨트롤러", "Kontroler gracza 1", "Controle do jogador 1", "Геймпад игрока 1", "玩家 1 的控制器", "玩家 1 的控制器" },
    ["Player 2 controller"] = { "وحدة تحكم اللاعب 2", "Controller von Spieler 2", "Mando del jugador 2", "Control del jugador 2", "Manette du joueur 2", "Controller del giocatore 2",
        "プレイヤー2のコントローラー", "플레이어 2 컨트롤러", "Kontroler gracza 2", "Controle do jogador 2", "Геймпад игрока 2", "玩家 2 的控制器", "玩家 2 的控制器" },
    ["None"] = { "لا يوجد", "Keiner", "Ninguno", "Ninguno", "Aucune", "Nessuno", "なし", "없음", "Brak", "Nenhum", "Нет", "无", "無" },
    ["Controller"] = { "وحدة التحكم", "Controller", "Mando", "Control", "Manette", "Controller", "コントローラー", "컨트롤러", "Kontroler", "Controle", "Геймпад", "控制器", "控制器" },
    ["%s controller"] = { "وحدة تحكم %s", "%s-Controller", "Mando %s", "Control %s", "Manette %s", "Controller %s", "%sコントローラー", "%s 컨트롤러", "Kontroler %s",
        "Controle %s", "Геймпад %s", "%s 控制器", "%s 控制器" },
    ["Keyboard and mouse"] = { "لوحة المفاتيح والفأرة", "Tastatur und Maus", "Teclado y ratón", "Teclado y mouse", "Clavier et souris", "Tastiera e mouse",
        "キーボードとマウス", "키보드와 마우스", "Klawiatura i mysz", "Teclado e mouse", "Клавиатура и мышь", "键盘和鼠标", "鍵盤和滑鼠" },
    -- who player 2 is
    ["Play as"] = { "الشخصية", "Spielen als", "Jugar como", "Jugar como", "Personnage", "Personaggio", "使用キャラクター", "플레이할 캐릭터", "Postać", "Jogar como", "Персонаж", "扮演角色", "扮演角色" },
    ["Player 2 plays as"] = { "شخصية اللاعب 2", "Spieler 2 spielt als", "El jugador 2 juega como", "El jugador 2 juega como", "Personnage du joueur 2", "Personaggio del giocatore 2",
        "プレイヤー2の使用キャラクター", "플레이어 2의 캐릭터", "Postać gracza 2", "Jogador 2 joga como", "Персонаж игрока 2", "玩家 2 扮演", "玩家 2 扮演" },
    ["Own character"] = { "الشخصية الأصلية", "Eigener Charakter", "Personaje propio", "Personaje propio", "Personnage créé", "Personaggio creato",
        "自分のキャラクター", "자신의 캐릭터", "Własna postać", "Personagem próprio", "Свой персонаж", "自己的角色", "自己的角色" },
    ["Character creator"] = { "إنشاء الشخصية", "Charaktererstellung", "Creación de personaje", "Creación de personaje", "Création de personnage", "Creazione personaggio",
        "キャラクター作成", "캐릭터 생성", "Tworzenie postaci", "Criação de personagem", "Создание персонажа", "角色创建", "角色建立" },
    ["Player 2's character creator"] = { "إنشاء شخصية اللاعب 2", "Charaktererstellung für Spieler 2", "Creación del personaje del jugador 2", "Creación del personaje del jugador 2",
        "Création du personnage du joueur 2", "Creazione del personaggio del giocatore 2", "プレイヤー2のキャラクター作成", "플레이어 2의 캐릭터 생성", "Tworzenie postaci gracza 2",
        "Criação do personagem do jogador 2", "Создание персонажа игрока 2", "玩家 2 的角色创建", "玩家 2 的角色建立" },
    -- player 2's own name, and the page to write it on
    ["Name"] = { "الاسم", "Name", "Nombre", "Nombre", "Nom", "Nome", "名前", "이름", "Imię", "Nome", "Имя", "名字", "名字" },
    ["Player 2's name"] = { "اسم اللاعب 2", "Name von Spieler 2", "Nombre del jugador 2", "Nombre del jugador 2", "Nom du joueur 2", "Nome del giocatore 2",
        "プレイヤー2の名前", "플레이어 2의 이름", "Imię gracza 2", "Nome do jogador 2", "Имя игрока 2", "玩家 2 的名字", "玩家 2 的名字" },
    ["Space"] = { "مسافة", "Leerzeichen", "Espacio", "Espacio", "Espace", "Spazio", "スペース", "띄어쓰기", "Spacja", "Espaço", "Пробел", "空格", "空格" },
    ["Delete"] = { "حذف", "Löschen", "Borrar", "Borrar", "Effacer", "Cancella", "削除", "지우기", "Usuń", "Apagar", "Удалить", "删除", "刪除" },
    ["Done"] = { "تم", "Fertig", "Listo", "Listo", "Terminé", "Fatto", "完了", "완료", "Gotowe", "Pronto", "Готово", "完成", "完成" },
    ["write"] = { "كتابة", "schreiben", "escribir", "escribir", "écrire", "scrivi", "入力", "입력", "wpisz", "escrever", "ввести", "输入", "輸入" },
    ["delete"] = { "حذف", "löschen", "borrar", "borrar", "effacer", "cancella", "削除", "지우기", "usuń", "apagar", "удалить", "删除", "刪除" },
    ["back"] = { "رجوع", "zurück", "volver", "volver", "retour", "indietro", "戻る", "뒤로", "wróć", "voltar", "назад", "返回", "返回" },
    -- the enemies
    ["Damage to enemies"] = { "الضرر على الأعداء", "Schaden an Gegnern", "Daño a los enemigos", "Daño a los enemigos", "Dégâts aux ennemis", "Danni ai nemici",
        "敵へのダメージ", "적에게 주는 피해", "Obrażenia zadawane wrogom", "Dano aos inimigos", "Урон врагам", "对敌人的伤害", "對敵人的傷害" },
    ["Full"] = { "كامل", "Voll", "Completo", "Completo", "Complets", "Completi", "各100%", "각각 100%", "Pełne", "Total", "Полный", "各 100%", "各 100%" },
    ["%d%% each"] = { "%d%% لكل لاعب", "je %d %%", "%d %% cada uno", "%d%% cada uno", "%d %% chacun", "%d%% ciascuno", "各%d%%", "각각 %d%%", "po %d%%", "%d%% cada", "по %d%%", "各 %d%%", "各 %d%%" },
    ["Enemies"] = { "الأعداء", "Gegner", "Enemigos", "Enemigos", "Ennemis", "Nemici", "敵", "적", "Wrogowie", "Inimigos", "Враги", "敌人", "敵人" },
    ["Take turns"] = { "يهاجمون بالتناوب", "Abwechselnd", "Por turnos", "Por turnos", "À tour de rôle", "A turno", "順番に攻撃", "차례로 공격", "Atakują po kolei", "Um de cada vez", "По очереди", "轮流攻击", "輪流攻擊" },
    ["Relentless"] = { "بلا هوادة", "Unerbittlich", "Implacables", "Implacables", "Implacables", "Implacabili", "容赦なく攻撃", "쉴 새 없이 공격", "Nieustępliwi", "Implacáveis", "Без передышки", "毫不留情", "毫不留情" },
    -- no ray tracing and no frame generation while both play (v111)
    ["Safe graphics"] = { "رسومات آمنة", "Sichere Grafik", "Gráficos seguros", "Gráficos seguros", "Graphismes sûrs", "Grafica sicura", "セーフグラフィック", "안전 그래픽", "Bezpieczna grafika", "Gráficos seguros", "Безопасная графика", "安全画质", "安全畫質" },
    ["On"] = { "تشغيل", "An", "Activado", "Activado", "Activé", "Attivo", "オン", "켜기", "Wł.", "Ligado", "Вкл.", "开", "開" },
    ["Off"] = { "إيقاف", "Aus", "Desactivado", "Desactivado", "Désactivé", "Disattivo", "オフ", "끄기", "Wył.", "Desligado", "Выкл.", "关", "關" },
    -- the line that tells the buttons (in Arabic each begins with an Arabic word, or the line would be set from the left)
    [": "] = { ": ", ": ", ": ", ": ", " : ", ": ", "：", ": ", ": ", ": ", ": ", "：", "：" },
    ["Enter"] = { "مفتاح Enter", "Eingabe", "Intro", "Enter", "Entrée", "Invio", "Enter", "Enter", "Enter", "Enter", "Enter", "Enter", "Enter" },
    ["Esc"] = { "مفتاح Esc", "Esc", "Esc", "Esc", "Échap", "Esc", "Esc", "Esc", "Esc", "Esc", "Esc", "Esc", "Esc" },
    ["A / Cross"] = { "أكس / A", "A / Kreuz", "A / Equis", "A / Equis", "A / Croix", "A / Croce", "A / ×", "A / ×", "A / Krzyżyk", "A / Xis", "A / Крест", "A / ×", "A / ×" },
    ["B / Circle"] = { "الدائرة / B", "B / Kreis", "B / Círculo", "B / Círculo", "B / Cercle", "B / Cerchio", "B / ○", "B / ○", "B / Kółko", "B / Círculo", "B / Круг", "B / ○", "B / ○" },
    ["Arrows"] = { "الأسهم", "Pfeiltasten", "Flechas", "Flechas", "Flèches", "Frecce", "矢印キー", "방향키", "Strzałki", "Setas", "Стрелки", "方向键", "方向鍵" },
    ["D-pad"] = { "أزرار الاتجاهات", "Richtungstasten", "Botones de dirección", "Botones de dirección", "Touches directionnelles", "Tasti direzionali",
        "方向ボタン", "방향 버튼", "Przyciski kierunku", "Botões de direção", "Кнопки направлений", "方向键", "方向按鈕" },
    ["choose"] = { "اختيار", "auswählen", "elegir", "elegir", "choisir", "scegli", "選択", "선택", "wybierz", "escolher", "выбрать", "选择", "選擇" },
    ["choose and change"] = { "اختيار وتغيير", "auswählen und ändern", "elegir y cambiar", "elegir y cambiar", "choisir et modifier", "scegli e cambia", "選択・変更", "선택 및 변경",
        "wybierz i zmień", "escolher e mudar", "выбрать и изменить", "选择和更改", "選擇和變更" },
    ["confirm"] = { "تأكيد", "bestätigen", "confirmar", "confirmar", "confirmer", "conferma", "決定", "확인", "potwierdź", "confirmar", "подтвердить", "确认", "確認" },
    ["close"] = { "إغلاق", "schließen", "cerrar", "cerrar", "fermer", "chiudi", "閉じる", "닫기", "zamknij", "fechar", "закрыть", "关闭", "關閉" },
    ["use this one"] = { "استخدام هذا الخيار", "übernehmen", "usar esta opción", "usar esta opción", "utiliser ce choix", "usa questa opzione", "これにする", "이것으로 변경",
        "użyj tego", "usar esta opção", "применить", "使用此项", "使用此項" },
    ["keep the old one"] = { "إبقاء الخيار السابق", "alte Auswahl behalten", "dejar la anterior", "dejar la anterior", "garder l'ancien", "mantieni la precedente", "元のままにする", "이전 설정 유지",
        "zostaw poprzednie", "manter a anterior", "оставить как было", "保留原来的", "保留原來的" },
    -- a window at the start, when the game was updated and this mod does not know that version ( | is a new line)
    ["The split screen mod is off.||It was made for another version of Hogwarts Legacy than the one installed here (the game was probably updated). The game itself works as usual; the split screen needs a newer version of the mod."] = {
        "تعديل الشاشة المقسمة متوقف.||صُمم لإصدار آخر من Hogwarts Legacy غير المثبت هنا (على الأرجح تم تحديث اللعبة). اللعبة نفسها تعمل كالمعتاد، أما الشاشة المقسمة فتحتاج إلى إصدار أحدث من التعديل.",
        "Die Mod für den geteilten Bildschirm ist aus.||Sie wurde für eine andere Version von Hogwarts Legacy gemacht als die hier installierte (das Spiel wurde wahrscheinlich aktualisiert). Das Spiel selbst läuft wie gewohnt; der geteilte Bildschirm braucht eine neuere Version der Mod.",
        "El mod de pantalla dividida está desactivado.||Se hizo para una versión de Hogwarts Legacy distinta de la que hay instalada (probablemente el juego se ha actualizado). El juego funciona como siempre; la pantalla dividida necesita una versión más reciente del mod.",
        "El mod de pantalla dividida está desactivado.||Se hizo para una versión de Hogwarts Legacy distinta de la que está instalada (probablemente el juego se actualizó). El juego funciona como siempre; la pantalla dividida necesita una versión más reciente del mod.",
        "Le mod d'écran partagé est désactivé.||Il a été fait pour une autre version de Hogwarts Legacy que celle installée ici (le jeu a probablement été mis à jour). Le jeu fonctionne comme d'habitude ; l'écran partagé a besoin d'une version plus récente du mod.",
        "La mod dello schermo condiviso è disattivata.||È stata fatta per una versione di Hogwarts Legacy diversa da quella installata qui (probabilmente il gioco è stato aggiornato). Il gioco funziona come sempre; per lo schermo condiviso serve una versione più recente della mod.",
        "画面分割MODはオフになっています。||このMODは、インストールされているものとは別のバージョンのHogwarts Legacy用です（ゲームが更新された可能性があります）。ゲーム自体は通常どおり動作します。画面分割には新しいバージョンのMODが必要です。",
        "화면 분할 모드가 꺼져 있습니다.||이 모드는 현재 설치된 것과 다른 버전의 Hogwarts Legacy용입니다(게임이 업데이트된 것으로 보입니다). 게임은 평소처럼 작동하며, 화면 분할을 사용하려면 새 버전의 모드가 필요합니다.",
        "Mod podzielonego ekranu jest wyłączony.||Powstał dla innej wersji Hogwarts Legacy niż ta, która jest tu zainstalowana (gra została prawdopodobnie zaktualizowana). Sama gra działa jak zwykle; podzielony ekran wymaga nowszej wersji moda.",
        "O mod de tela dividida está desativado.||Ele foi feito para uma versão do Hogwarts Legacy diferente da que está instalada aqui (o jogo provavelmente foi atualizado). O jogo em si funciona normalmente; a tela dividida precisa de uma versão mais nova do mod.",
        "Мод разделённого экрана выключен.||Он сделан для другой версии Hogwarts Legacy, а не для той, что установлена здесь (вероятно, игра обновилась). Сама игра работает как обычно; для разделённого экрана нужна более новая версия мода.",
        "分屏模组已关闭。||此模组是为另一个版本的 Hogwarts Legacy 制作的，与这里安装的版本不同（游戏可能已更新）。游戏本身照常运行；分屏需要更新版本的模组。",
        "分割畫面模組已關閉。||此模組是為另一個版本的 Hogwarts Legacy 製作的，與這裡安裝的版本不同（遊戲可能已更新）。遊戲本身照常運作；分割畫面需要更新版本的模組。" },
}
-- The letters to write a name with, besides A to Z: the ones with marks (large, small), and alphabets of their own (large and
-- small, or two kinds of letters that are not that). Korean and Chinese names are written with the keyboard.
T.marks = {
    deDE = { "ÄÖÜß", "äöüß" }, esES = { "ÁÉÍÓÚÜÑ", "áéíóúüñ" }, esMX = { "ÁÉÍÓÚÜÑ", "áéíóúüñ" }, frFR = { "ÀÂÆÇÉÈÊËÎÏÔŒÙÛÜŸ", "àâæçéèêëîïôœùûüÿ" },
    itIT = { "ÀÈÉÌÍÒÓÙÚ", "àèéìíòóùú" }, plPL = { "ĄĆĘŁŃÓŚŹŻ", "ąćęłńóśźż" }, ptBR = { "ÁÀÂÃÉÊÍÓÔÕÚÇ", "áàâãéêíóôõúç" },
}
T.alphabets = {
    ruRU = { "АБВГДЕЁЖЗИЙКЛМНОПРСТУФХЦЧШЩЪЫЬЭЮЯ", "абвгдеёжзийклмнопрстуфхцчшщъыьэюя", cases = true },
    arAE = { "ابتثجحخدذرزسشصضطظعغفقكلمنهويءآأإؤئىة" },
    jaJP = { "あいうえおかきくけこさしすせそたちつてとなにぬねのはひふへほまみむめもやゆよらりるれろわをんがぎぐげござじずぜぞだぢづでどばびぶべぼぱぴぷぺぽぁぃぅぇぉっゃゅょー",
        "アイウエオカキクケコサシスセソタチツテトナニヌネノハヒフヘホマミムメモヤユヨラリルレロワヲンガギグゲゴザジズゼゾダヂヅデドバビブベボパピプペポァィゥェォッャュョー" },
}
for i, l in ipairs(T.langs) do T.langs[l] = i end
return T
