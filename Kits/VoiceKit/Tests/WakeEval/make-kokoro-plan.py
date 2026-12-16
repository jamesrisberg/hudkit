#!/usr/bin/env python3
"""Generate Kokoro render plans (TSV: output_path<TAB>voice<TAB>speed<TAB>text) for
custom wake-word training and evaluation with `KokoroRenderTests`.

Uses a strict speaker split across the 28 English Kokoro-82M voices in `KokoroModels`:
- 22 train voices for training positives, phrase-specific hard negatives, and shared negatives
- 6 held-out test voices (2 US F, 2 US M, 1 UK F, 1 UK M) for clean + continuous eval

Hard negatives can be discovered automatically from Misaki's built-in `us_gold.json` G2P
lexicon by phoneme edit distance (excluding any `--exclude` words kept strictly for eval).

Example:
  python3 Tests/WakeEval/make-kokoro-plan.py /tmp/wake-kokoro "Hey Computer" \
      --exclude commuter,pewter,tutor,scooter,composer
"""
import argparse
import json
import os
import re

TRAIN_VOICES = [
    "af_alloy", "af_aoede", "af_heart", "af_jessica", "af_kore",
    "af_nicole", "af_nova", "af_river", "af_sarah",
    "am_adam", "am_eric", "am_fenrir", "am_liam", "am_onyx", "am_puck", "am_santa",
    "bf_alice", "bf_isabella", "bf_lily",
    "bm_daniel", "bm_fable", "bm_lewis",
]
TEST_VOICES = [
    "af_bella", "af_sky",
    "am_michael", "am_echo",
    "bf_emma",
    "bm_george",
]

# Diverse public conversational sentences + "Hey ..." greetings (none containing target wake phrases).
SHARED_NEGATIVE_SENTENCES = [
    "The quick brown fox jumps over the lazy dog near the river bank.",
    "Can you send me the quarterly budget spreadsheet before noon today?",
    "I think the meeting got moved to Thursday afternoon in conference room B.",
    "We should probably grab some coffee before diving into the pull request.",
    "Let me check my calendar and get back to you in about ten minutes.",
    "The weather forecast says it might rain all weekend across the coast.",
    "Did you hear what happened during the game last night? It went to overtime.",
    "Please remember to lock the front door when you leave the office tonight.",
    "I left my charger on the kitchen counter right next to the toaster.",
    "That new restaurant downtown has incredible noodles and friendly service.",
    "Could you turn the music down just a little bit while I take this call?",
    "We need to order more paper towels, coffee beans, and sparkling water.",
    "The train was delayed by fifteen minutes because of a signal problem.",
    "She finished reading the entire trilogy over the holiday weekend.",
    "Let's review the deployment checklist one more time before tagging a release.",
    "Have you tried restarting the router or switching to the five gigahertz band?",
    "My dog always barks whenever the delivery truck pulls up to the driveway.",
    "The museum opens at ten in the morning and stays open until six.",
    "I accidentally muted myself during the presentation and talked for two minutes.",
    "Can someone share the link to the design mockups in the team channel?",
    "There are twenty seven open issues left in the milestone for next month.",
    "The sourdough bread came out crisp on the outside and soft in the middle.",
    "Remember to save your changes before switching branches in the terminal.",
    "He walked three miles along the beach watching the tide come in.",
    "The flight from Boston to Chicago departs from gate fourteen at eight thirty.",
    "Why does the printer always run out of ink right when you need a boarding pass?",
    "We planted tomatoes, basil, rosemary, and peppers in the backyard garden.",
    "Her presentation covered latency budgets, memory usage, and battery life.",
    "I'm going to take a quick walk around the block to clear my head.",
    "The documentary about deep sea exploration had stunning underwater footage.",
    "Check whether the backup script completed without errors overnight.",
    "You can park in the garage behind the library for two dollars an hour.",
    "The orchestra played Beethoven's seventh symphony to a packed concert hall.",
    "Let's grab lunch at the taco truck on Fifth Street around twelve thirty.",
    # Conversational "Hey ..." greetings so the classifier does not fire on "Hey" alone.
    "Hey there, how is your day going so far?",
    "Hey everyone, thanks for joining the call on short notice.",
    "Hey buddy, did you see the message I sent earlier?",
    "Hey wait a second, I think you dropped your keys.",
    "Hey listen, we really need to finish this report before five.",
    "Hey look at that sunset out the window right now.",
    "Hey guys, what do you want to order for dinner tonight?",
    "Hey friend, it has been way too long since we caught up.",
    "Hey excuse me, do you know where the nearest subway station is?",
    "Hey sorry to interrupt, do you have a quick minute?",
    "Hey morning, did you sleep well last night?",
    "Hey folks, let's get started with the weekly standup.",
    "Hey please don't forget to attach the slides to the email.",
    "Hey check this out, the build finally turned green.",
    "Hey can you hand me that notebook on the desk?",
    "Hey stop for a second and listen to that bird outside.",
    "Hey what time does the movie actually start tonight?",
    "Hey how did the interview go this afternoon?",
    "Hey where did you put the extra set of headphones?",
    "Hey thanks a ton for helping debug that race condition.",
    "Hey Siri, what is the weather like in Seattle?",
    "Hey Google, set a timer for twelve minutes.",
    "Hey Alexa, turn off the living room lights.",
    "Hey doctor, my knee has been aching after running.",
    "Hey partner, ready to review the contract terms?",
    "Hey captain, the wind is picking up from the northwest.",
    "Hey neighbor, I brought over some extra lemons from our tree.",
    "Hey teacher, could you explain that last equation again?",
    "Hey coach, what drills are we running at practice today?",
    "Hey mister, your backpack zipper is wide open.",
    # Technical, everyday, numbers, short commands
    "The monitor flickered briefly when I plugged in the display cable.",
    "Typing on a mechanical keyboard feels crisp and responsive.",
    "The terminal window stays hidden until you press the shortcut.",
    "Open the browser and navigate to the local documentation server.",
    "The microphone level meter shows a steady green bar during speech.",
    "Audio samples are resampled to sixteen kilohertz mono floating point.",
    "The neural engine processes short clips in about a hundred milliseconds.",
    "A soft glow from the desk lamp illuminated the cluttered workbench.",
    "Campers hung a bright flashlight inside the tent before midnight.",
    "The candle flickered gently as the evening breeze drifted through.",
    "Shadows danced across the stone courtyard beneath the moonlight.",
    "Please compute the average latency across all fifty test runs.",
    "Computing the spectrogram takes less than one millisecond per frame.",
    "The compiler warned about an unused variable on line forty two.",
    "Daily commuters crowded onto the platform waiting for the express train.",
    "A classical composer spent months refining the second movement.",
    "They exchanged friendly banter while setting up the picnic table.",
    "A ceramic planter sat on the windowsill filled with green ferns.",
    "We saw a deer with tall antlers standing near the edge of the woods.",
    "The pattern on the rug combined geometric triangles and woven stripes.",
]


def slugify(text: str) -> str:
    return re.sub(r"[^a-z0-9]+", "-", text.lower()).strip("-")


def levenshtein(a: str, b: str) -> int:
    if len(a) < len(b):
        a, b = b, a
    prev = list(range(len(b) + 1))
    for ca in a:
        cur = [prev[0] + 1]
        for j, cb in enumerate(b, 1):
            cur.append(min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (ca != cb)))
        prev = cur
    return prev[-1]


def misaki_neighbors(word: str, lexicon_path: str, exclude: set[str], limit: int = 18) -> list[str]:
    if not os.path.exists(lexicon_path):
        return []
    with open(lexicon_path, encoding="utf-8") as f:
        lex = json.load(f)

    def pron(w: str):
        v = lex.get(w)
        if isinstance(v, dict):
            return v.get("DEFAULT", next(iter(v.values()), None))
        return v if isinstance(v, str) else None

    target_p = pron(word.lower())
    if not target_p:
        return []
    cands = []
    for w in lex:
        if not w.isalpha() or not w.islower() or w == word.lower() or w in exclude:
            continue
        p = pron(w)
        if not p:
            continue
        d = levenshtein(target_p, p)
        if 1 <= d <= 3:
            cands.append((d, w))
    cands.sort()
    return [w for _, w in cands[:limit]]


def generate_hard_negatives(phrase: str, lexicon_path: str, exclude: set[str]) -> list[str]:
    words = [w for w in re.split(r"\s+", phrase.strip()) if w]
    if not words:
        return []
    prefix = words[0]
    tail = words[-1]
    hard = [
        prefix,
        tail,
        f"this {tail.lower()}",
        f"that {tail.lower()}",
        f"your {tail.lower()}",
        f"our {tail.lower()}",
        f"old {tail.lower()}",
        f"new {tail.lower()}",
        f"use {tail.lower()}",
        f"about {tail.lower()}",
    ]
    for nbr in misaki_neighbors(tail, lexicon_path, exclude, limit=20):
        hard.append(f"{prefix} {nbr}")
    return list(dict.fromkeys(hard))[:30]


def main():
    script_dir = os.path.dirname(os.path.abspath(__file__))
    default_lex = os.path.normpath(
        os.path.join(script_dir, "../../Vendor/Kokoro/Packages/Misaki/Sources/Misaki/Resources/us_gold.json")
    )
    ap = argparse.ArgumentParser(description="Generate Kokoro render plan for custom wake-word evaluation.")
    ap.add_argument("out_dir", help="Root folder where rendered WAVs and plan.tsv will be written")
    ap.add_argument("phrase", help='Wake phrase, e.g. "Hey Computer"')
    ap.add_argument("--exclude", default="", help="Comma-separated words to exclude from hard negatives (for fair eval)")
    ap.add_argument("--lexicon", default=default_lex, help="Path to Misaki us_gold.json")
    ap.add_argument("--include-shared", action="store_true", help="Also emit shared general negative sentences")
    args = ap.parse_args()

    slug = slugify(args.phrase)
    exclude = {w.strip().lower() for w in args.exclude.split(",") if w.strip()}
    rows = []

    # 1. Training positives: 22 train voices x 3 speeds = 66 clips
    p_train = os.path.join(args.out_dir, slug, "train_positives")
    for v in TRAIN_VOICES:
        for spd in (0.80, 1.00, 1.25):
            rows.append((os.path.join(p_train, f"{slug}-{v}-{int(spd*100)}-v0.wav"), v, spd, args.phrase))

    # 2. Held-out test positives: 6 unseen voices x 3 speeds + 2 continuous sentences each
    p_test = os.path.join(args.out_dir, slug, "test_positives")
    p_cont = os.path.join(args.out_dir, slug, "test_continuous")
    for v in TEST_VOICES:
        for spd in (0.85, 1.00, 1.25):
            rows.append((os.path.join(p_test, f"{slug}-{v}-{int(spd*100)}.wav"), v, spd, args.phrase))
        rows.append((os.path.join(p_cont, f"{slug}-cont-{v}-0.wav"), v, 1.00, f"{args.phrase}, what time is it?"))
        rows.append((os.path.join(p_cont, f"{slug}-cont-{v}-1.wav"), v, 1.00, f"{args.phrase}, open the terminal."))

    # 3. Automatic phrase-specific hard negatives: 30 x 2 train voices = 60 clips
    h_dir = os.path.join(args.out_dir, slug, "train_hard_negatives")
    for idx, text in enumerate(generate_hard_negatives(args.phrase, args.lexicon, exclude)):
        for k in range(2):
            v = TRAIN_VOICES[(idx * 5 + k * 7) % len(TRAIN_VOICES)]
            spd = (0.92, 1.08)[(idx + k) % 2]
            rows.append((os.path.join(h_dir, f"hard-{idx:03d}-{k}-{v}.wav"), v, spd, text))

    # 4. Optional shared general negatives (84 sentences, reusable across all phrases)
    if args.include_shared:
        g_dir = os.path.join(args.out_dir, "shared_negatives")
        for idx, sent in enumerate(SHARED_NEGATIVE_SENTENCES):
            v = TRAIN_VOICES[idx % len(TRAIN_VOICES)]
            spd = (0.90, 1.00, 1.12)[idx % 3]
            rows.append((os.path.join(g_dir, f"gen-{idx:03d}-a-{v}.wav"), v, spd, sent))

    os.makedirs(args.out_dir, exist_ok=True)
    plan_path = os.path.join(args.out_dir, f"plan-{slug}.tsv")
    with open(plan_path, "w", encoding="utf-8") as f:
        for out_path, voice, spd, text in rows:
            f.write(f"{out_path}\t{voice}\t{spd:.2f}\t{text}\n")
    print(f"Wrote {len(rows)} entries to {plan_path}")


if __name__ == "__main__":
    main()
