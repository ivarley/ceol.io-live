"""Listen live: the change detector on a microphone (or a recorded night played
at real speed), behind a certainty meter a person can answer.

The bench's causal path, run as audio arrives (`lab.bench.stream`): pitch
tracked on each new stretch of audio by the three front ends, notes rebuilt
every hop from the last 24 s with `causal_notes`, a pool scored with
`ChunkScorer` and one step of `Decoder`. Nothing here is a second
implementation of any of it.

The page shows the decoder's top five with ten-segment bars, from "what I
think right now". Tapping a name says "this is it" (`Decoder.confirm`); "None
of these" rules the shown names out (`Decoder.rule_out`), keeps them out for
`rule_out_s`, and widens the search for as long. Everything is kept under
lab/data/listen/<started>/: the audio as heard, each state shown, and every
tap with its time, so a night listened to becomes a night to label.

    lab listen                         # the browser's microphone
    lab listen --recording 137 --start-min 90 --speed 1
"""

import json
import os
import threading
import time
import webbrowser

import numpy as np

from lab import paths

SR = 22050
HOP_MS = 4000
POOL_MS = 24000
TRACK_CONTEXT_MS = 2000


def add_parser(sub):
    p = sub.add_parser("listen", help="the change detector live, behind a certainty meter")
    p.add_argument("--recording", type=int, help="play this prepared night instead of the microphone")
    p.add_argument("--start-min", type=float, default=0.0, help="with --recording: start this far in")
    p.add_argument("--speed", type=float, default=1.0, help="with --recording: 1 is real time")
    p.add_argument("--port", type=int, default=8430)
    p.add_argument("--phone", action="store_true",
                   help="also serve the page on the network, so a phone on the same Wi-Fi or hotspot can "
                        "show it and tap; the laptop's browser still does the listening")
    p.add_argument("--no-open", action="store_true")
    p.add_argument("--rule-out-s", type=float, default=30.0)
    p.set_defaults(func=main)


def pack_heard(t_ms, ctx, feats, heard_ms):
    """A step's hearing as the phone sends it (spec 053, "Listening on the
    phone"): {"type": "heard", "t_ms", "heard_ms", "notes": {tracker: [[t0_ms,
    t1_ms, midi], ...]}, "features": {...}}. Times in whole ms, pitches whole
    semitones: what the notes carry anyway."""
    notes = {name: [[int(round(n["t0_ms"])), int(round(n["t1_ms"])), int(n["midi"])] for n in ns]
             for name, ns in ctx.items()}
    clean = {k: (None if v is None else (int(v) if k == "grouping" else float(v))) for k, v in feats.items()}
    return {"type": "heard", "t_ms": int(t_ms), "heard_ms": int(heard_ms), "notes": notes, "features": clean}


def unpack_heard(msg):
    """-> (t_ms, ctx, feats, heard_ms) from `pack_heard`'s message."""
    ctx = {name: [{"t0_ms": a, "t1_ms": b, "midi": m} for a, b, m in ns] for name, ns in msg["notes"].items()}
    return int(msg["t_ms"]), ctx, dict(msg.get("features") or {}), msg.get("heard_ms")


class LiveStore:
    """Audio as it arrives, readable by absolute time like `AudioStore`, and
    written to a file as it goes (wav or flac, by its extension).

    `keep_s`: hold only the most recent this-many seconds in memory (the
    listener reads at most the last 24 s); None keeps everything, which a
    three-hour night makes about a gigabyte."""

    def __init__(self, path, keep_s=None):
        import soundfile as sf

        self.sr = SR
        self._chunks, self._n, self._base = [], 0, 0   # samples written; first sample held
        self._keep = None if keep_s is None else int(keep_s * SR)
        self._lock = threading.Lock()
        fmt = "FLAC" if path.endswith(".flac") else "WAV"
        self._file = sf.SoundFile(path, "w", samplerate=SR, channels=1, subtype="PCM_16", format=fmt)

    @property
    def duration_ms(self):
        return int(1000 * self._n / SR)

    def append(self, y):
        y = np.asarray(y, dtype=np.float32)
        with self._lock:
            self._chunks.append(y)
            self._n += len(y)
            self._file.write(y)
            self._file.flush()

    def read(self, t0_ms, t1_ms):
        a, b = int(t0_ms * SR / 1000), int(t1_ms * SR / 1000)
        with self._lock:
            if len(self._chunks) > 1:
                self._chunks = [np.concatenate(self._chunks)]
            buf = self._chunks[0] if self._chunks else np.zeros(0, dtype=np.float32)
            if self._keep is not None and len(buf) > 2 * self._keep:
                drop = len(buf) - self._keep
                buf = buf[drop:]
                self._chunks, self._base = [buf], self._base + drop
            base = self._base
        return buf[max(0, a - base):max(0, min(b - base, len(buf)))]

    def close(self):
        self._file.close()


# A name a person gives ("it's called kesh"): its words against a tune's name.
NAME_SKIP = {"the", "a", "an"}
# a name matching at most this many tunes has them all scored on every chunk
# (ChunkScorer.extra), whatever the shortlist proposes
NAME_SCORE_ALL = 60


def name_words(text):
    """A name's words, for matching: lower case, accents and apostrophes
    gone ("Mason's" -> "masons"), and without "the", "a", "an"."""
    import unicodedata

    s = unicodedata.normalize("NFKD", str(text or "")).encode("ascii", "ignore").decode().lower()
    s = s.replace("'", "").replace("\u2019", "")
    words = "".join(c if c.isalnum() else " " for c in s).split()
    return [w for w in words if w not in NAME_SKIP]


def name_matches(hint_words, name):
    """Every word given starts a word of the name ("kesh" -> "The Kesh",
    "mason ap" -> "The Mason's Apron"). No words given, no match."""
    if not hint_words:
        return False
    words = name_words(name)
    return all(any(w.startswith(h) for w in words) for h in hint_words)


class Models:
    """Everything a listener reads and never changes, loaded once and shared
    by every stream: the three trackers, the session's repertoire index, the
    whole corpus's index (the fallback), the aligner's sequences, the
    tune-ness model. About 3 GB, most of it the corpus and PyTorch."""

    def __init__(self, transpose=0, merged=False, tempo=None):
        from lab.analysis.tuneness import TunenessModel
        from lab.bench.retrieval import Aligner
        from lab.corpus.index import Index
        from lab.frontends import get_frontend

        self.frontends = [get_frontend(n) for n in ("yin", "basic_pitch", "pesto")]
        self.index = Index.load("repertoire", n=6, fold_octaves=True)
        self.fallback = Index.load("all", n=6, fold_octaves=True)
        self.names, self.types = self.fallback.tune_names, self.fallback.tune_types
        # transpose="fifths" is the key allowance (spec 053, 2026-09-29): a tune
        # may be played a fifth or two from every setting's key (Mac's Fancy).
        self.aligner = Aligner(reading="notes", mode="replace", shortlist=10 ** 6, candidate_set="all",
                               transpose=transpose)
        self.tuneness = TunenessModel.load()
        self.n_settings = {t: len(v) for t, v in self.aligner.sequences.by_tune.items()}
        # merged shortlists (spec 053, "One corpus for every session"): every
        # session shortlists from the whole corpus, and from its own tunes or,
        # having none, from the popular ones (>= 100 thesession.org tunebooks)
        self.merged = merged
        # tempo evidence (analysis.tempo.TempoModel), or None
        self.tempo = tempo
        self.popular = None
        if merged:
            from lab.corpus.index import candidate_tune_ids

            self.popular = candidate_tune_ids("popular")
        # eighths per round of each tune, for the meter's count of rounds played
        # (ChangeWatch); without the dump every tune counts by time instead
        from lab.analysis.form import RoundLengths

        try:
            self.round_lengths = RoundLengths()
        except OSError:
            self.round_lengths = lambda tune_id: None


class ChangeWatch:
    """The meter's "the tune may have changed": the tune shown is no longer
    claimed, until its belief is back at FULL or another tune is shown.

    rule "rounds" (`rounds`, a RoundLengths): the tune has been at FULL since
    it was shown, has gone round ROUNDS times or more (time since it was
    shown, over the beat heard times its eighths per round), and its belief
    falls under DOUBT. A tune with no readable setting counts as having gone
    round once it has been shown HELD_MS. The player's idea (2026-10-08): a
    tune played through and then doubted has almost surely changed.

    rule "held" (`rounds` None): at FULL for HELD_MS, then under HELD_DOUBT."""

    FULL, DOUBT, ROUNDS = 0.99, 0.8, 1.8
    HELD_MS, HELD_DOUBT = 40000, 0.95

    def __init__(self, rounds=None):
        self.rounds = rounds
        self.tune = self.changing = None
        self.changing_since = None

    def _reset(self, tune, t):
        self.tune, self.since, self.last_t = tune, t, t
        self.full_since, self.gone_round, self.period = None, 0.0, None
        self.changing = None

    def step(self, t, belief, shown, none, period_ms=None):
        """One state in: `belief` {tune: p}, the tune `shown` (None for
        none), the belief in "not a tune", the beat heard (ms, or None).
        -> the tune that may have changed, or None."""
        from lab.analysis.follow import eighth

        if none > 0.5 or shown is None:
            self.tune = self.changing = None
            return None
        if shown != self.tune:
            self._reset(shown, t)
        if period_ms:
            self.period = eighth(period_ms)
        per_round = self.rounds(shown) if self.rounds is not None else None
        if per_round and self.period:
            self.gone_round += (t - self.last_t) / (self.period * per_round)
        self.last_t = t
        p = belief.get(shown, 0.0)
        if p >= self.FULL:
            self.changing = None
            if self.full_since is None:
                self.full_since = t
            return None
        if self.changing is not None or self.full_since is None:
            return self.changing
        if self.rounds is None:
            doubted = p < self.HELD_DOUBT and t - self.full_since >= self.HELD_MS
        else:
            played = self.gone_round >= self.ROUNDS if per_round else t - self.since >= self.HELD_MS
            doubted = p < self.DOUBT and played
        if doubted:
            self.changing, self.changing_since = shown, t
        return self.changing


class Hearer:
    """The hearing half of a listener: audio -> notes per tracker and the
    step's features. Needs only the trackers, so it is what a phone runs when
    it listens for itself (spec 053, "Listening on the phone"); the Swift port
    is checked against this one."""

    def __init__(self, store, frontends=None, keep_s=None):
        from lab.frontends import get_frontend

        self.store = store
        self.frontends = frontends or [get_frontend(n) for n in ("yin", "basic_pitch", "pesto")]
        self.tracks = {fe.name: ([], [], []) for fe in self.frontends}
        self.frames_keep_ms = None if keep_s is None else 60000
        self.tracked_to = 0

    def _track(self, t, lap=None):
        a = max(0, self.tracked_to - TRACK_CONTEXT_MS)
        y = self.store.read(a, t)
        if len(y) < SR // 2:
            return
        for fe in self.frontends:
            times, f0, voiced = fe.track(y, SR)
            if lap:
                lap(f"track_{fe.name}")
            times = np.asarray(times, dtype=float) + a
            keep = times >= self.tracked_to
            tt, ff, vv = self.tracks[fe.name]
            tt.append(times[keep])
            ff.append(np.asarray(f0, dtype=float)[keep])
            vv.append(np.asarray(voiced, dtype=float)[keep])
        self.tracked_to = t

    def _frames(self, name):
        tt, ff, vv = self.tracks[name]
        if len(tt) > 1:   # keep the lists short
            self.tracks[name] = ([np.concatenate(tt)], [np.concatenate(ff)], [np.concatenate(vv)])
            tt, ff, vv = self.tracks[name]
        if self.frames_keep_ms is not None and len(tt[0]) and tt[0][0] < self.tracked_to - 2 * self.frames_keep_ms:
            keep = tt[0] >= self.tracked_to - self.frames_keep_ms
            self.tracks[name] = ([tt[0][keep]], [ff[0][keep]], [vv[0][keep]])
            tt, ff, vv = self.tracks[name]
        return tt[0], ff[0], vv[0]

    def hear(self, t, lap, timing):
        """Audio -> (notes per tracker over the last POOL_MS, features)."""
        from lab.analysis.tuneness import audio_features
        from lab.bench.stream import causal_notes

        self._track(t, lap)
        a = max(0, t - POOL_MS)
        ctx = {}
        for fe in self.frontends:
            ctx[fe.name] = causal_notes(fe, self._frames(fe.name), self.store, a, t)
            lap(f"notes_{fe.name}")
        from lab.bench.stream import _SPAN

        for k in ("pulse_ms", "attacks_ms"):     # inside the notes, worked out once a step
            if k in _SPAN.get("shared", {}):
                timing[f"notes_{k[:-3]}"] = _SPAN["shared"][k]
        frames = {fe.name: self._frames(fe.name) for fe in self.frontends}
        feats = audio_features(self.store, t, frames)
        lap("features")
        return ctx, feats

    def heard(self, t, lap=None, timing=None):
        """-> `pack_heard`'s message for the step at `t`."""
        ctx, feats = self.hear(t, lap or (lambda name: None), {} if timing is None else timing)
        return pack_heard(t, ctx, feats, self.store.duration_ms)


class Listener:
    def __init__(self, out_dir, models=None, rule_out_s=30.0, audio_name="audio.wav", keep_s=None,
                 session_tunes=None, second_tier=None, nu_partly=0.0, drop_release_s=None, hop_ms=HOP_MS,
                 change_rule="rounds", audio=True):
        from lab.bench.stream import ChunkScorer, Decoder

        m = models or Models()
        self.out_dir = out_dir
        # audio=False: the phone does the hearing and sends notes; no audio here
        self.store = LiveStore(os.path.join(out_dir, audio_name), keep_s=keep_s) if audio else None
        self.hearer = Hearer(self.store, m.frontends, keep_s=keep_s) if audio else None
        self.frontends = m.frontends
        self.names, self.types = m.names, m.types
        self.tempo = m.tempo
        # the follower's live configuration (lab/configs/follower.json)
        if m.merged:
            own = set(session_tunes) if session_tunes else m.popular
            # `second_tier` (popular tunes, for a session with a short history):
            # shortlisted with the session's own, discounted by `nu_partly` of
            # an outside tune's discount
            partly = (set(second_tier) - own) if second_tier else None
            self.shortlist_sets = own | partly if partly else own
            self.scorer = ChunkScorer(m.fallback, m.aligner, window_ms=6000,
                                      shortlists=[(None, 100), (self.shortlist_sets, 100)], preferred=own,
                                      partly=partly)
        else:
            self.shortlist_sets = None
            self.scorer = ChunkScorer(m.index, m.aligner, window_ms=6000, fallback_index=m.fallback,
                                      fallback_top=20)
        # tune-ness (spec, "Is this a tune at all?") and the charge on hubs
        self.tuneness = m.tuneness
        # the decoder was tuned a step every 4 s; a shorter hop scales its
        # evidence and its chance of a change per step, so a second of audio
        # counts the same (the 6 s windows overlap more, not less)
        self.hop_ms = hop_ms
        k = hop_ms / HOP_MS
        self.decoder = Decoder(lam=40.0 * k, p_switch=0.05 * k, nu=0.05, gamma=self.tuneness.meta["gamma"],
                               kappa=self.tuneness.meta["kappa"], n_settings=m.n_settings, nu_partly=nu_partly)
        self.decoder.reset()
        self.next_t = hop_ms
        self.rule_out_s = rule_out_s
        # the player's idea (2026-10-08): a tune held at full belief whose belief
        # then drops has ended (or its set has); let it go at once, for this
        # long, as a "none of these" tap does, rather than wait for it to fade
        self.drop_release_s = drop_release_s
        self._held, self._held_steps = None, 0
        self.change_watch = ChangeWatch(
            rounds=getattr(m, "round_lengths", lambda tune_id: None) if change_rule == "rounds" else None)
        self.banned = {}          # tune -> until (ms of audio)
        self.widen_until = 0
        # what a person says about what is playing: its type (the tunes of these
        # types only, lower case; None, any) and that it isn't a tune (a song, a
        # story: nothing named until they say otherwise)
        self.only_types = None
        self.not_tune = False
        # a name a person gave: its words, and the tunes it matches (None, none
        # given)
        self.name_hint = None
        self.named = None
        self.state = {"status": "waiting for audio", "t_ms": 0, "top": [], "none": 1.0, "history": []}
        self.lock = threading.Lock()
        self._states = open(os.path.join(out_dir, "states.jsonl"), "a")
        self._taps = open(os.path.join(out_dir, "taps.jsonl"), "a")
        self.running = True

    # -- the causal path, a hop at a time ---------------------------------

    def step(self, t):
        """One step from audio: hear (audio -> notes and features), then
        decide (notes and features -> what is playing). A phone listening for
        itself does the hearing and sends what it heard (`step_heard`)."""
        started = time.time()
        clock = [time.perf_counter()]
        timing = {}

        def lap(name):
            now = time.perf_counter()
            timing[name] = round(1000 * (now - clock[0]))
            clock[0] = now

        ctx, feats = self.hear(t, lap, timing)
        self.decide(t, ctx, feats, started, lap, timing)

    def step_heard(self, t, ctx, feats, heard_ms=None):
        """One step from notes and features worked out elsewhere (the phone):
        `ctx` {tracker: [{"t0_ms", "t1_ms", "midi"}]} over the last POOL_MS,
        `feats` the step's beat and music-detector features (`audio_features`).
        `heard_ms`: how much audio the phone has heard, for the lag."""
        started = time.time()
        clock = [time.perf_counter()]
        timing = {}

        def lap(name):
            now = time.perf_counter()
            timing[name] = round(1000 * (now - clock[0]))
            clock[0] = now

        self.heard_ms = heard_ms
        self.decide(t, ctx, feats, started, lap, timing)

    def hear(self, t, lap, timing):
        return self.hearer.hear(t, lap, timing)

    def decide(self, t, ctx, feats, started, lap, timing):
        """Notes and features -> the shortlist, the aligner, tune-ness, the
        decoder, and the state."""
        from lab.analysis.tuneness import with_evidence

        # a type said: the wide shortlist, as most of it is of other types
        wide = t < self.widen_until or self.only_types is not None or self.named is not None
        if self.shortlist_sets is not None:
            top = 300 if wide else 100
            self.scorer.shortlists = [(None, top), (self.shortlist_sets, top)]
        else:
            self.scorer.pool_top, self.scorer.fallback_top = (300, 60) if wide else (100, 20)
        chunk = self.scorer.score(t, ctx)
        lap("shortlist_align")
        self._period_ms = feats.get("period_ms")       # the beat, for counting rounds (ChangeWatch)
        chunk["tune_logodds"] = self.tuneness.logodds(with_evidence(feats, chunk))
        if self.tempo is not None and chunk["scores"]:
            # each candidate's cost for the beat heard, by its type (analysis.tempo)
            cost = self.tempo.penalties(feats.get("period_ms"), feats.get("grouping"), feats.get("pulse_strength"))
            if cost:
                for tid in chunk["scores"]:
                    chunk["scores"][tid] -= cost.get((self.types.get(tid) or "").lower(), 0.0)
                chunk["floor"] = min(chunk["scores"].values())
        lap("decide")
        self.timing = timing          # each part of this step, ms: reported with the state
        with self.lock:      # a tap changes the decoder from the server's thread
            self._decide(t, chunk, wide, started)

    def _decide(self, t, chunk, wide, started):
        from lab.bench.stream import NONE

        self.banned = {k: v for k, v in self.banned.items() if v > t}
        if self.not_tune:
            self._not_a_tune(t, chunk, wide, started)
            return
        if self._hinted():
            chunk["scores"] = {k: v for k, v in chunk["scores"].items()
                               if k in self.scorer.pinned or self._allowed(k)}
            chunk["outside"] = [k for k in chunk.get("outside", []) if k in chunk["scores"]]
            if "partly" in chunk:
                chunk["partly"] = [k for k in chunk["partly"] if k in chunk["scores"]]
            chunk["floor"] = min(chunk["scores"].values()) if chunk["scores"] else 0.0
        if self.banned:
            chunk["scores"] = {k: v for k, v in chunk["scores"].items() if k not in self.banned}
            chunk["outside"] = [k for k in chunk.get("outside", []) if k not in self.banned]
            chunk["floor"] = min(chunk["scores"].values()) if chunk["scores"] else 0.0
        shown = self.decoder.step(chunk)
        # a confirmed tune is held while the decoder agrees, and let go once
        # it moves on (the set has changed tune)
        if self.scorer.pinned and shown not in self.scorer.pinned:
            self.scorer.pinned = set()
        belief = self.decoder.belief(8)
        if self.drop_release_s:
            self._watch_drop(t, dict(belief), NONE)
        none = next((p for s, p in belief if s == NONE), 0.0)
        top = [{"tune_id": int(s), "name": self.names.get(s), "type": self.types.get(s),
                "p": round(p, 4), "outside": s in set(chunk.get("outside", []))}
               for s, p in belief if s != NONE and s not in self.banned
               and (not self._hinted() or s in self.scorer.pinned or self._allowed(s))][:5]
        hist = self.state["history"]
        now = None if shown == NONE else int(shown)
        changing = self.change_watch.step(t, dict(belief), now, none, getattr(self, "_period_ms", None))
        if now is not None and (not hist or hist[-1]["tune_id"] != now):
            hist.append({"tune_id": now, "name": self.names.get(now), "from_ms": t})
        self.state = {"status": "listening", "t_ms": t, "top": top, "none": round(none, 4),
                      "tuneness": round(1 / (1 + np.exp(-chunk.get("tune_logodds", 0.0))), 3),
                      "shown": now, "notes": chunk["n_notes"], "wide": wide,
                      "changing": None if changing is None else
                      {"tune_id": int(changing), "name": self.names.get(changing),
                       "since_ms": self.change_watch.changing_since},
                      "compute_ms": int(1000 * (time.time() - started)),
                      "timing": getattr(self, "timing", None),
                      "lag_ms": self._heard_ms() - t, "history": hist[-8:]}
        self._say_hints()
        self._states.write(json.dumps({k: v for k, v in self.state.items() if k != "history"}) + "\n")
        self._states.flush()

    def _say_hints(self):
        """The state says what a person has said: the types it names only, and
        the name given with how many tunes it matches."""
        if self.only_types is not None:
            self.state["types"] = sorted(self.only_types)
        if self.named is not None:
            self.state["name"] = self.name_hint
            self.state["name_matches"] = len(self.named)

    def _not_a_tune(self, t, chunk, wide, started):
        """A person said this isn't a tune (a song, say): all belief on "not a
        tune", nothing named, until they say otherwise (the client does after a
        minute). The decoder starts again from there."""
        from lab.bench.stream import NONE

        self.decoder.confirm(NONE)
        self.scorer.pinned = set()
        self._held, self._held_steps = None, 0
        self.state = {"status": "listening", "t_ms": t, "top": [], "none": 1.0,
                      "tuneness": round(1 / (1 + np.exp(-chunk.get("tune_logodds", 0.0))), 3),
                      "shown": None, "notes": chunk["n_notes"], "wide": wide, "changing": None,
                      "not_tune": True, "compute_ms": int(1000 * (time.time() - started)),
                      "timing": getattr(self, "timing", None),
                      "lag_ms": self._heard_ms() - t, "history": self.state["history"][-8:]}
        self._say_hints()
        self._states.write(json.dumps({k: v for k, v in self.state.items() if k != "history"}) + "\n")
        self._states.flush()

    def _of_type(self, tune_id):
        return (self.types.get(tune_id) or "").lower() in self.only_types

    def _hinted(self):
        return self.only_types is not None or self.named is not None

    def _allowed(self, tune_id):
        """Of the type said and its like, and matching the name given."""
        if self.only_types is not None and not self._of_type(tune_id):
            return False
        return self.named is None or tune_id in self.named

    def _hints_changed(self):
        """After a type or a name: the scorer scores only tunes allowed, every
        tune the name matches (a few), and the tunes believed now that are not
        allowed are let go at once."""
        from lab.bench.stream import NONE

        hinted = self._hinted()
        self.scorer.allow = self._allowed if hinted else None
        named = self.named or set()
        self.scorer.extra = {k for k in named if self._allowed(k)} if len(named) <= NAME_SCORE_ALL else set()
        if hinted:
            self.decoder.rule_out([s for s in getattr(self.decoder, "_ids", ())
                                   if s != NONE and s not in self.scorer.pinned and not self._allowed(s)])

    def _heard_ms(self):
        if self.store is not None:
            return self.store.duration_ms
        return getattr(self, "heard_ms", None) or 0

    HELD_P, HELD_MS, DROP_P = 0.99, 40000, 0.9

    def _watch_drop(self, t, belief, none_state):
        """A tune held at HELD_P or more for HELD_MS whose belief falls under
        DROP_P has ended: ruled out for drop_release_s. Over thirteen labelled
        nights such a drop was a changeover 59% of the time, a set's end 38%,
        and mid-tune 3% (26 of 817); it came at 89% of the changeovers."""
        if self._held is not None:
            p = belief.get(self._held, 0.0)
            if p >= self.HELD_P:
                self._held_steps += 1
                return
            if p < self.DROP_P:
                if self._held_steps * self.hop_ms >= self.HELD_MS:
                    gone = self._held
                    self.decoder.rule_out([gone])
                    self.banned[gone] = t + int(self.drop_release_s * 1000)
                    self.widen_until = t + int(self.drop_release_s * 1000)
                self._held, self._held_steps = None, 0
            return
        for s, p in belief.items():
            if s != none_state and p >= self.HELD_P:
                self._held, self._held_steps = s, 1
                break

    def run(self):
        while self.running:
            if self.store.duration_ms >= self.next_t:
                try:
                    self.step(self.next_t)
                except Exception as e:      # keep listening; say what went wrong
                    with self.lock:
                        self.state["status"] = f"error at {self.next_t} ms: {e!r}"
                    import traceback

                    traceback.print_exc()
                self.next_t += self.hop_ms
            else:
                time.sleep(0.1)

    # -- what a person says ------------------------------------------------

    def tap(self, action, tune_id=None, shown=(), types=None, on=None, why=None, name=None):
        t = self._heard_ms()
        with self.lock:
            if action == "type":
                # "it's a jig": only tunes of these types (the client sends the
                # type and its like); none, any type again. The tunes believed
                # now that are of another type are let go at once.
                wanted = {str(x).lower() for x in (types or ()) if x}
                self.only_types = wanted or None
                self._hints_changed()
            elif action == "name":
                # "it's called kesh": only tunes whose name has those words, and
                # those few scored whatever the shortlist says; none, any name
                words = name_words(name)
                self.name_hint = " ".join(str(name or "").split()) if words else None
                self.named = {k for k, v in self.names.items() if name_matches(words, v)} if words else None
                self._hints_changed()
            elif action == "not_tune":
                # "this isn't a tune": nothing is named until it is off again
                self.not_tune = bool(on)
                if self.not_tune:
                    self.scorer.pinned = set()
            if action == "this" and tune_id is not None:
                self.decoder.confirm(int(tune_id))
                self.scorer.pinned = {int(tune_id)}
            elif action == "none":
                ids = [int(x) for x in shown]
                self.decoder.rule_out(ids)
                for x in ids:
                    self.banned[x] = t + int(self.rule_out_s * 1000)
                self.widen_until = t + int(self.rule_out_s * 1000)
            line = {"t_ms": t, "wall": time.time(), "action": action, "tune_id": tune_id,
                    "name": self.names.get(tune_id), "shown": list(shown)}
            if action == "type":
                line["types"] = sorted(self.only_types or ())
            elif action == "name":
                line["name_hint"] = self.name_hint
                line["name_matches"] = None if self.named is None else len(self.named)
            elif action == "not_tune":
                line["on"] = self.not_tune
            if why:
                line["why"] = why
            self._taps.write(json.dumps(line) + "\n")
            self._taps.flush()

    def close(self):
        self.running = False
        if self.store is not None:
            self.store.close()
        self._states.close()
        self._taps.close()


def _resample(y, sr):
    if sr == SR:
        return y
    from fractions import Fraction

    from scipy.signal import resample_poly

    f = Fraction(SR, int(sr)).limit_denominator(1000)
    return resample_poly(y, f.numerator, f.denominator).astype(np.float32)


def _play(listener, rid, start_min, speed):
    """A prepared night fed in at `speed` times real time, from `start_min`."""
    import soundfile as sf

    with sf.SoundFile(paths.wav_path(rid)) as f:
        f.seek(int(start_min * 60 * f.samplerate))
        block = int(0.5 * f.samplerate)
        while listener.running:
            y = f.read(block, dtype="float32")
            if len(y) == 0:
                break
            if y.ndim > 1:
                y = y.mean(axis=1)
            listener.store.append(_resample(y, f.samplerate))
            time.sleep(0.5 / speed)


def main(args):
    import http.server
    import socketserver

    stamp = time.strftime("%Y%m%d-%H%M%S")
    out_dir = paths.ensure_dir(paths.data("listen", stamp + (f"-r{args.recording}" if args.recording else "")))
    print("loading the trackers, the indexes and the aligner's sequences ...", flush=True)
    listener = Listener(out_dir, rule_out_s=args.rule_out_s)
    with open(os.path.join(out_dir, "meta.json"), "w") as f:
        json.dump({"started": stamp, "recording": args.recording, "start_min": args.start_min,
                   "speed": args.speed, "hop_ms": HOP_MS, "decoder": listener.decoder.params()}, f, indent=1)
    threading.Thread(target=listener.run, daemon=True).start()
    if args.recording:
        threading.Thread(target=_play, args=(listener, args.recording, args.start_min, args.speed),
                         daemon=True).start()
    page = os.path.join(os.path.dirname(__file__), "listen.html")
    mode = {"source": "recording" if args.recording else "microphone", "recording": args.recording,
            "start_min": args.start_min}

    class Handler(http.server.BaseHTTPRequestHandler):
        def log_message(self, *a):
            pass

        def _json(self, obj, code=200):
            body = json.dumps(obj).encode()
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def _recording(self):
            """The night being played, with byte ranges so the page can seek."""
            path = paths.wav_path(args.recording)
            size = os.path.getsize(path)
            first, last = 0, size - 1
            rng = self.headers.get("Range", "")
            if rng.startswith("bytes="):
                a, _, b = rng[6:].split(",")[0].partition("-")
                first = int(a) if a else 0
                last = min(size - 1, int(b)) if b else min(size - 1, first + 4 * 1024 * 1024)
                self.send_response(206)
                self.send_header("Content-Range", f"bytes {first}-{last}/{size}")
            else:
                self.send_response(200)
            self.send_header("Content-Type", "audio/wav")
            self.send_header("Accept-Ranges", "bytes")
            self.send_header("Content-Length", str(last - first + 1))
            self.end_headers()
            with open(path, "rb") as f:
                f.seek(first)
                self.wfile.write(f.read(last - first + 1))

        def do_GET(self):
            if self.path.startswith("/recording.wav") and args.recording:
                return self._recording()
            if self.path.startswith("/state"):
                with listener.lock:
                    return self._json({**listener.state, "heard_ms": listener.store.duration_ms, "mode": mode})
            body = open(page, "rb").read()
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def do_POST(self):
            n = int(self.headers.get("Content-Length") or 0)
            data = self.rfile.read(n)
            if self.path.startswith("/audio"):
                if args.recording:
                    return self._json({"ignored": "playing a recording"})
                sr = int(self.headers.get("X-Sample-Rate") or SR)
                listener.store.append(_resample(np.frombuffer(data, dtype="<f4"), sr))
                return self._json({"ok": True})
            if self.path.startswith("/tap"):
                msg = json.loads(data or b"{}")
                listener.tap(msg.get("action"), msg.get("tune_id"), msg.get("shown") or ())
                return self._json({"ok": True})
            self._json({"error": "unknown"}, 404)

    class Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
        daemon_threads = True
        allow_reuse_address = True

    httpd = Server(("0.0.0.0" if args.phone else "127.0.0.1", args.port), Handler)
    url = f"http://localhost:{args.port}/"
    print(f"serving {url}   saving to {out_dir}   (ctrl-c to stop)", flush=True)
    if args.phone:
        import socket
        import subprocess

        try:   # the name macOS advertises on the local network
            host = subprocess.run(["scutil", "--get", "LocalHostName"], capture_output=True,
                                  text=True, timeout=5).stdout.strip() + ".local"
        except (OSError, subprocess.SubprocessError):
            host = socket.gethostname()
        print(f"on the phone: http://{host}:{args.port}/ "
              f"(same Wi-Fi or hotspot; start listening in the laptop's browser)", flush=True)
    if not args.no_open:
        threading.Timer(0.4, lambda: webbrowser.open(url)).start()
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        print("\nstopped")
    finally:
        listener.close()
    return 0
