# Animations to look at

RaceMenu shows every `.txt` file of this folder under Animation > Test. One file per mod; it is read anew each time the
Animation list opens, so a new line needs no restart and no new RaceMenu.

    [Undressing > Swim bag]
    clip      gameplay@interaction_prop@ambient@outfit_swap@swimbag/lf_base   changing clothes
    scenario  stand_stretch                                                   waking up
    face      mood_injured_1                                                  in pain

- `[Group > Smaller group]`: where the lines below it are found. As many levels as needed.
- `clip`: dictionary, `/`, clip. `scenario` and `face`: the name in the game's files. After the name: what it is for.
- `#` starts a remark. A line that can't be read is named in vise.log.

`tried.tsv` is written by RaceMenu: each animation that was started, and `plays`, `shown` (a face; nobody can check that),
`missing`, `not loaded` or `no start`. The last line of a name counts.
