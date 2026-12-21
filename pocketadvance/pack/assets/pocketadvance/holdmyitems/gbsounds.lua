-- made by Pocket Console's tools/gen_sounds.py, copied by tools/copy_gb_sounds.py: which instrument sounds the pack has
shared.pocketadvance_gb_sounds = {
    tone = { base = 32.703, steps = 32 },     -- a piece every quarter octave
    noise = { base = 1024, steps = 19 },   -- every half octave of the noise clock
    hit = { base = 1024, steps = 10, lengths = { 0.02, 0.03, 0.045, 0.07, 0.1, 0.15, 0.22 } },
    duties = { 0, 1, 2, 1 },     -- pieces for 12.5, 25, 50 and 75 %
    sine = 1.5,     -- size of the pure tones; 1 is as big as a channel's full swing
}
