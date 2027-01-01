HOGWARTS LEGACY SPLIT SCREEN v115
Two players, one PC, one game.

Works with the Steam version of December 2, 2026 (build 26707981).
On any other version the mod stays off and tells you so when the game starts.


INSTALL

1. Close the game.
2. In Steam: right-click Hogwarts Legacy > Manage > Browse local files.
   The folder that opens holds a folder called "Phoenix".
3. Unpack this zip there. "Phoenix" merges with the one already there; no file of the game is replaced.
4. Start the game as usual and load your save.

If the game does not start, install Microsoft's "Visual C++ Redistributable 2015-2022 (x64)" and try again.
If you already use UE4SS with other mods, copy only
   Phoenix\Binaries\Win64\ue4ss\Mods\HLSplitProbe
into your own "Mods" folder. The mod was made and tested with UE4SS 3.0.1-1218; older ones may not work.


LINUX AND STEAM DECK

The mod is made and tested on Windows. An early version also worked on a Steam Deck. On Linux or SteamOS:

1. Unpack the zip as described above (on a Steam Deck: in Desktop Mode).
2. In Steam: right-click Hogwarts Legacy > Properties > General > Launch Options, and enter this line:

     WINEDLLOVERRIDES="dwmapi.dll=n,b" %command%

   Without it, Proton uses its own dwmapi.dll and the mod does not start.
3. If the game or the mod does not start:
     - choose another Proton version under Properties > Compatibility (Proton 10 or Proton Experimental),
     - add "vcrun2022" to the game with Protontricks.

To remove the mod, also clear the launch option.


PLAY

Whoever is playing is player 1. Player 1's save, quests and progress count.

  Start on another controller             player 2 joins
  Hold Start for 2 seconds (player 2)     player 2 leaves
  Press both sticks in for 1 second,      split screen menu: who uses which controller,
  or F1 on the keyboard                   player 2's character, damage, enemies, safe graphics
  D-pad right                             each player's own spell menu

Only one controller? One of you plays with keyboard and mouse.
  - Playing with the keyboard: press Start on the controller, and player 2 joins with it.
    If that controller was used for playing just before, Start opens the game's menu as usual; then use "Add player 2".
  - Playing with the controller: open the split screen menu and choose "Add player 2".
    Player 2 gets the keyboard and mouse.

PlayStation controllers need Steam Input: in Steam, right-click the game > Properties > Controller.

Player 2 has their own look, equipment, spells and chosen potion or plant. The mod keeps them in its own files, not in
your save. Potions and plants themselves are shared with player 1.

Player 2 can also play as a character of the game: Poppy, Sebastian, Natty, Professor Fig, Deek and 27 more.
Once player 2 has joined: split screen menu > "Play as", then choose with left and right. It changes the look and the
voice; player 2's equipment still counts but is not shown. The first entry of the list is player 2's own character.
A character says only the spells the game has recorded for them and is silent for the others.

Once player 2 has joined: split screen menu > "Character creator": the game's own one, for player 2's own character. The
last page has the voice (which one, and how high), the first and last name and the dormitory. The difficulty is not
shown there: it belongs to player 1's game.

Split screen menu > "Name" changes only the name. The rules are the game's: a first and a last name of up to 12 letters
each, no digits, no words the game refuses. Leave both empty to be called "Player 2". With a controller, choose the
letters; with the keyboard, type it. The equipment page always shows it; the subtitles
show the character's name while player 2 plays as one of the game's.


GOOD TO KNOW

- Join while player 1 stands on the ground and no scene is running. Otherwise player 2 waits and joins right after.
- The mod's menu is in the language of the game. In other languages than English, "Play as", "Character creator",
  "Name", "Add player 2" and "Safe graphics" are written in that language. Voices are the game's own: characters speak
  the language the game speaks.
- Crashes or wrong pictures with two players? Player 1's split screen menu > "Safe graphics": On. While both play there is
  then no ray tracing and no frame generation; your settings come back when player 2 leaves. It goes on by itself when the
  game ended while player 2 was joining. After using it, changes to ray tracing in the game's own menu may need a restart.
- Intel's frame generation (in the game's display options) adds no pictures while both play. It goes on by itself when
  player 2 leaves.
- On a broom the split screen menu opens too; the broom waits in the air while it is open.
- Quest talks are started by player 1.
- Scenes, shops, talks and the big menus use the whole screen.
- In the story's cutscenes player 2 is not in the picture, and is back right after.
- The players can be as far apart as they like. A trip, a secret door or a scene that takes one of them somewhere else takes
  both.
- Split screen menu > "Bring player 2 here" (player 2: "Go to player 1") brings player 2 next to player 1 from anywhere.
  While player 1 is flying, it waits for the landing.
- The game saves by itself as you play, also with two players. If you want to be safe, first copy the folder
     %LOCALAPPDATA%\Hogwarts Legacy\Saved\SaveGames


UPDATE

Close the game and unpack the new zip over the old one. Player 2's things stay.


REMOVE

Close the game, then delete these two in Phoenix\Binaries\Win64:
   dwmapi.dll
   the folder ue4ss       (player 2's look, equipment and spells are in there too)
Your saves are not touched. If you had UE4SS before, delete only ue4ss\Mods\HLSplitProbe.


Loads through UE4SS (github.com/UE4SS-RE/RE-UE4SS, MIT licence, see ue4ss\LICENSE).
If something goes wrong, the log is ue4ss\UE4SS.log. Each time player 2 joins, it notes your processor, memory, graphics
card, graphics settings and frames a second. It stays on your PC; the mod sends nothing.
