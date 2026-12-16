#!/usr/bin/env python3
"""Train an MLX classifier head on openWakeWord embeddings using Mac-generated Kokoro
audio + pure-DSP augmentation (zero 17.5 GB negative-bank download), and export a drop-in
`.onnx` (IR version 7, opset 13) compatible with VoiceKit's `OpenWakeWordEngine`.

Run via uv (requires no permanent Python environment):
  uv run --python 3.12 --with mlx --with onnxruntime --with numpy --with soundfile \
      --with scipy --with onnx --no-project python3 Tests/WakeEval/train-wake-mlx.py \
      --models "$HOME/Library/Application Support/MacHUD/Voice/Models/openwakeword-hey-jarvis-v0.1" \
      --kokoro-root /tmp/wake-kokoro --slug hey-computer --out /tmp/hey-computer.onnx
"""
import argparse
import glob
import math
import os
import time
import numpy as np
import soundfile as sf
from scipy import signal
import onnx
from onnx import TensorProto, helper, numpy_helper
import onnxruntime as ort
import mlx.core as mx
import mlx.nn as nn
import mlx.optimizers as optim


class FeatureExtractor:
    """Bit-faithful port of `OpenWakeWordEngine.swift` mel + embedding stages."""

    def __init__(self, models_dir: str):
        opts = ort.SessionOptions()
        opts.intra_op_num_threads = 1
        opts.inter_op_num_threads = 1
        self.mel_sess = ort.InferenceSession(
            os.path.join(models_dir, "melspectrogram.onnx"), opts, providers=["CPUExecutionProvider"]
        )
        self.emb_sess = ort.InferenceSession(
            os.path.join(models_dir, "embedding_model.onnx"), opts, providers=["CPUExecutionProvider"]
        )
        self.mel_in = self.mel_sess.get_inputs()[0].name
        self.emb_in = self.emb_sess.get_inputs()[0].name
        self.init_feats = self._make_init_feats()

    def _make_init_feats(self) -> np.ndarray:
        # Exact SplitMix64 pre-fill matching OpenWakeWordEngine.swift
        noise = np.empty(64000, dtype=np.float32)
        s = 0x41524348
        for i in range(64000):
            s = (s + 0x9E3779B97F4A7C15) & 0xFFFFFFFFFFFFFFFF
            z = s
            z = ((z ^ (z >> 30)) * 0xBF58476D1CE4E5B9) & 0xFFFFFFFFFFFFFFFF
            z = ((z ^ (z >> 27)) * 0x94D049BB133111EB) & 0xFFFFFFFFFFFFFFFF
            z = z ^ (z >> 31)
            noise[i] = float(int(z % 2000) - 1000)
        spec = self.mel_sess.run(None, {self.mel_in: noise[None, :]})[0].reshape(-1, 32) / 10.0 + 2.0
        wins = np.stack([spec[i : i + 76] for i in range(0, len(spec) - 76 + 1, 8)], axis=0)[..., None]
        return self.emb_sess.run(None, {self.emb_in: wins})[0].reshape(-1, 96).astype(np.float32)

    def embeddings(self, samples: np.ndarray, batch_size: int = 256) -> np.ndarray:
        pcm = np.trunc(np.clip(samples, -1.0, 1.0) * 32767.0).astype(np.float32)
        n_frames = len(pcm) // 1280
        if n_frames == 0:
            return np.zeros((0, 96), dtype=np.float32)
        m0 = self.mel_sess.run(None, {self.mel_in: pcm[:1280][None, :]})[0].reshape(-1, 32) / 10.0 + 2.0
        mel_parts = [np.ones((76, 32), dtype=np.float32), m0]
        end_indices = [76 + len(m0)]
        if n_frames > 1:
            starts = np.arange(1, n_frames) * 1280 - 480
            chunks = pcm[starts[:, None] + np.arange(1760)[None, :]]
            cur_end = end_indices[0]
            for b0 in range(0, len(chunks), batch_size):
                batch = chunks[b0 : b0 + batch_size]
                out = self.mel_sess.run(None, {self.mel_in: batch})[0].reshape(len(batch), -1, 32) / 10.0 + 2.0
                t_len = out.shape[1]
                mel_parts.append(out.reshape(-1, 32))
                for _ in range(len(batch)):
                    cur_end += t_len
                    end_indices.append(cur_end)
        all_mels = np.concatenate(mel_parts, axis=0)
        emb_out = np.empty((n_frames, 96), dtype=np.float32)
        for b0 in range(0, n_frames, batch_size):
            b1 = min(n_frames, b0 + batch_size)
            wins = np.stack([all_mels[end_indices[k] - 76 : end_indices[k]] for k in range(b0, b1)], axis=0)[..., None]
            emb_out[b0:b1] = self.emb_sess.run(None, {self.emb_in: wins})[0].reshape(-1, 96)
        return emb_out


def load_16k(path: str) -> np.ndarray:
    audio, sr = sf.read(path, dtype="float32")
    if audio.ndim > 1:
        audio = audio.mean(axis=1)
    if sr != 16000:
        g = math.gcd(sr, 16000)
        audio = signal.resample_poly(audio, 16000 // g, sr // g).astype(np.float32)
    return audio


def trim_silence(x: np.ndarray, thresh: float = 0.01, pad: int = 480):
    win = 160
    n = len(x) // win
    if n == 0:
        return 0, len(x)
    rms = np.sqrt(np.mean(x[: n * win].reshape(n, win) ** 2, axis=1))
    peak = rms.max()
    if peak < 1e-5:
        return 0, len(x)
    active = np.where(rms >= max(thresh, peak * 0.05))[0]
    if len(active) == 0:
        return 0, len(x)
    return max(0, int(active[0]) * win - pad), min(len(x), int(active[-1] + 1) * win + pad)


def make_rirs(rng: np.random.Generator, count: int = 12):
    rirs = []
    sr = 16000
    for _ in range(count):
        rt60 = rng.uniform(0.12, 0.45)
        length = int(rt60 * sr)
        t = np.arange(length, dtype=np.float32) / sr
        ir = rng.standard_normal(length).astype(np.float32) * np.exp(-6.9078 * t / rt60)
        ir[0] = 1.0
        for _ in range(4):
            d = int(rng.uniform(0.005, 0.04) * sr)
            if d < length:
                ir[d] += rng.uniform(0.15, 0.5) * rng.choice([-1.0, 1.0])
        b, a = signal.butter(2, rng.uniform(2500, 6500) / (sr / 2))
        ir = signal.lfilter(b, a, ir).astype(np.float32)
        ir /= np.sqrt(np.sum(ir ** 2) + 1e-8)
        rirs.append(ir)
    return rirs


def make_noise(rng: np.random.Generator, length: int, kind: str, babble_pool=None) -> np.ndarray:
    if kind == "white":
        n = rng.standard_normal(length).astype(np.float32)
    elif kind in ("pink", "brown"):
        spec = np.fft.rfft(rng.standard_normal(length))
        freqs = np.fft.rfftfreq(length, d=1 / 16000.0)
        freqs[0] = 1.0
        spec /= np.sqrt(freqs) if kind == "pink" else freqs
        n = np.fft.irfft(spec, n=length).astype(np.float32)
    elif kind == "babble" and babble_pool:
        n = np.zeros(length, dtype=np.float32)
        for _ in range(3):
            clip = babble_pool[int(rng.integers(0, len(babble_pool)))]
            if len(clip) < length:
                clip = np.tile(clip, (length // max(1, len(clip))) + 1)
            off = int(rng.integers(0, max(1, len(clip) - length)))
            n += clip[off : off + length]
    else:
        n = rng.standard_normal(length).astype(np.float32)
    return (n / np.sqrt(np.mean(n ** 2) + 1e-10)).astype(np.float32)


def place_in_context(clip, rng, neg_pool, rirs, augment: bool = True):
    """Place a clip into matched zero/room-tone/speech context and return (audio, dry_end_sample)."""
    s, e = trim_silence(clip)
    core = clip[s:e] if e > s else clip
    dry_len = len(core)
    if augment:
        y = core.copy()
        if rng.random() < 0.45:
            factor = rng.uniform(0.92, 1.08)
            y = signal.resample(y, max(1600, int(round(len(y) / factor)))).astype(np.float32)
        dry_len = len(y)
        if rng.random() < 0.55:
            ir = rirs[int(rng.integers(0, len(rirs)))]
            wet = signal.fftconvolve(y, ir, mode="full")[: len(y) + 2000].astype(np.float32)
            mix = rng.uniform(0.25, 0.80)
            y = mix * wet + (1.0 - mix) * np.pad(y, (0, len(wet) - len(y)))
        if rng.random() < 0.35:
            if rng.random() < 0.5:
                b, a = signal.butter(2, rng.uniform(120, 350) / 8000.0, btype="high")
            else:
                b, a = signal.butter(2, rng.uniform(3500, 6500) / 8000.0, btype="low")
            y = signal.lfilter(b, a, y).astype(np.float32)
        rms = np.sqrt(np.mean(y ** 2) + 1e-8)
        target_rms = 10 ** (rng.uniform(-24.0, -6.0) / 20.0)
        y = y * (target_rms / rms)
        if rng.random() < 0.65:
            kind = rng.choice(["white", "pink", "brown", "babble"])
            n = make_noise(rng, len(y), kind, neg_pool)
            y = y + n * (target_rms / (10 ** (rng.uniform(6.0, 26.0) / 20.0)))
        core = np.clip(y, -1.0, 1.0).astype(np.float32)
    else:
        rms = np.sqrt(np.mean(core ** 2) + 1e-8)
        target_rms = 10 ** (rng.uniform(-22.0, -10.0) / 20.0)
        core = np.clip(core * (target_rms / rms), -1.0, 1.0).astype(np.float32)

    def ctx(length, mode):
        if mode == "zero":
            return np.zeros(length, dtype=np.float32)
        if mode == "room" or not neg_pool:
            return make_noise(rng, length, "pink") * rng.uniform(0.0005, 0.008)
        src = neg_pool[int(rng.integers(0, len(neg_pool)))]
        if len(src) >= length:
            off = int(rng.integers(0, len(src) - length + 1))
            return (src[off : off + length] * rng.uniform(0.3, 1.0)).astype(np.float32)
        return np.pad(src * rng.uniform(0.3, 1.0), (length - len(src), 0)).astype(np.float32)

    lead_mode = rng.choice(["zero", "room", "speech"], p=[0.35, 0.35, 0.30])
    trail_mode = rng.choice(["zero", "room", "speech"], p=[0.35, 0.30, 0.35])
    lead = ctx(int(rng.uniform(0.9, 1.8) * 16000), lead_mode)
    if lead_mode == "speech":
        lead = np.concatenate([lead, np.zeros(int(rng.uniform(0.05, 0.25) * 16000), dtype=np.float32)])
    trail = ctx(int(rng.uniform(0.7, 1.3) * 16000), trail_mode)
    if trail_mode == "speech":
        trail = np.concatenate([np.zeros(int(rng.uniform(0.03, 0.20) * 16000), dtype=np.float32), trail])

    full = np.clip(np.concatenate([lead, core, trail]), -1.0, 1.0).astype(np.float32)
    return full, len(lead) + dry_len


class WakeMLP(nn.Module):
    def __init__(self, in_dim: int = 1536, hidden: int = 64, dropout: float = 0.35):
        super().__init__()
        self.fc1 = nn.Linear(in_dim, hidden)
        self.ln1 = nn.LayerNorm(hidden)
        self.drop1 = nn.Dropout(dropout)
        self.fc2 = nn.Linear(hidden, hidden)
        self.ln2 = nn.LayerNorm(hidden)
        self.drop2 = nn.Dropout(dropout)
        self.fc3 = nn.Linear(hidden, 1)

    def __call__(self, x):
        if x.ndim == 3:
            x = x.reshape(x.shape[0], -1)
        x = self.drop1(nn.relu(self.ln1(self.fc1(x))))
        x = self.drop2(nn.relu(self.ln2(self.fc2(x))))
        return self.fc3(x).squeeze(-1)


def export_onnx(model: WakeMLP, out_path: str):
    """Export WakeMLP as ONNX IR v7 / opset 13 (compatible with ORT 1.24.2 and OpenWakeWordEngine)."""
    inits = [
        numpy_helper.from_array(np.array(model.fc1.weight, dtype=np.float32), "w1"),
        numpy_helper.from_array(np.array(model.fc1.bias, dtype=np.float32), "b1"),
        numpy_helper.from_array(np.array(model.ln1.weight, dtype=np.float32), "g1"),
        numpy_helper.from_array(np.array(model.ln1.bias, dtype=np.float32), "bt1"),
        numpy_helper.from_array(np.array(model.fc2.weight, dtype=np.float32), "w2"),
        numpy_helper.from_array(np.array(model.fc2.bias, dtype=np.float32), "b2"),
        numpy_helper.from_array(np.array(model.ln2.weight, dtype=np.float32), "g2"),
        numpy_helper.from_array(np.array(model.ln2.bias, dtype=np.float32), "bt2"),
        numpy_helper.from_array(np.array(model.fc3.weight, dtype=np.float32), "w3"),
        numpy_helper.from_array(np.array(model.fc3.bias, dtype=np.float32), "b3"),
        numpy_helper.from_array(np.array([1e-5], dtype=np.float32), "eps"),
        numpy_helper.from_array(np.array([2.0], dtype=np.float32), "two"),
    ]

    def ln(inp, g, bt, p):
        return [
            helper.make_node("ReduceMean", [inp], [f"{p}_m"], axes=[-1], keepdims=1),
            helper.make_node("Sub", [inp, f"{p}_m"], [f"{p}_d"]),
            helper.make_node("Pow", [f"{p}_d", "two"], [f"{p}_sq"]),
            helper.make_node("ReduceMean", [f"{p}_sq"], [f"{p}_v"], axes=[-1], keepdims=1),
            helper.make_node("Add", [f"{p}_v", "eps"], [f"{p}_ve"]),
            helper.make_node("Sqrt", [f"{p}_ve"], [f"{p}_s"]),
            helper.make_node("Div", [f"{p}_d", f"{p}_s"], [f"{p}_n"]),
            helper.make_node("Mul", [f"{p}_n", g], [f"{p}_sc"]),
            helper.make_node("Add", [f"{p}_sc", bt], [f"{p}_o"]),
        ]

    nodes = [
        helper.make_node("Flatten", ["input"], ["flat"], axis=1),
        helper.make_node("Gemm", ["flat", "w1", "b1"], ["h1_pre"], transB=1),
        *ln("h1_pre", "g1", "bt1", "ln1"),
        helper.make_node("Relu", ["ln1_o"], ["h1"]),
        helper.make_node("Gemm", ["h1", "w2", "b2"], ["h2_pre"], transB=1),
        *ln("h2_pre", "g2", "bt2", "ln2"),
        helper.make_node("Relu", ["ln2_o"], ["h2"]),
        helper.make_node("Gemm", ["h2", "w3", "b3"], ["logit"], transB=1),
        helper.make_node("Sigmoid", ["logit"], ["output"]),
    ]
    graph = helper.make_graph(
        nodes,
        "wake_mlp",
        [helper.make_tensor_value_info("input", TensorProto.FLOAT, [1, 16, 96])],
        [helper.make_tensor_value_info("output", TensorProto.FLOAT, [1, 1])],
        initializer=inits,
    )
    onnx_model = helper.make_model(graph, opset_imports=[helper.make_opsetid("", 13)])
    onnx_model.ir_version = 7
    onnx.checker.check_model(onnx_model)
    onnx.save(onnx_model, out_path)


def main():
    ap = argparse.ArgumentParser(description="Train a custom MLX wake classifier head and export ONNX.")
    ap.add_argument("--models", required=True, help="Directory with melspectrogram.onnx and embedding_model.onnx")
    ap.add_argument("--kokoro-root", required=True, help="Output directory produced by make-kokoro-plan.py + KokoroRenderTests")
    ap.add_argument("--slug", required=True, help="Phrase folder slug under --kokoro-root, e.g. hey-computer")
    ap.add_argument("--out", required=True, help="Output .onnx path")
    ap.add_argument("--shared-cache", default=None, help="Optional .npy cache for shared negative windows")
    ap.add_argument("--hidden", type=int, default=64)
    ap.add_argument("--seed", type=int, default=42)
    args = ap.parse_args()

    rng = np.random.default_rng(args.seed)
    fx = FeatureExtractor(args.models)
    rirs = make_rirs(rng)

    pos_files = sorted(glob.glob(os.path.join(args.kokoro_root, args.slug, "train_positives", "*.wav")))
    hard_files = sorted(glob.glob(os.path.join(args.kokoro_root, args.slug, "train_hard_negatives", "*.wav")))
    gen_files = sorted(glob.glob(os.path.join(args.kokoro_root, "shared_negatives", "*.wav")))
    if not pos_files or not gen_files:
        raise SystemExit("Missing rendered Kokoro WAVs; run make-kokoro-plan.py and KokoroRenderTests first.")

    t0 = time.time()
    pos_clips = [load_16k(f) for f in pos_files]
    hard_clips = [load_16k(f) for f in hard_files]
    gen_clips = [load_16k(f) for f in gen_files]

    pos_wins, early_wins = [], []
    for clip in pos_clips:
        for rep in range(6):
            full, end_s = place_in_context(clip, rng, gen_clips, rirs, augment=(rep >= 2))
            emb = fx.embeddings(full)
            seq = np.concatenate([fx.init_feats[-15:], emb], axis=0)
            f_end = int(round(end_s / 1280.0))
            for f in range(max(5, f_end - 1), min(len(emb), f_end + 3)):
                pos_wins.append(seq[f : f + 16])
            for f in range(5, max(5, f_end - 5)):
                if rng.random() < 0.35:
                    early_wins.append(seq[f : f + 16])

    if args.shared_cache and os.path.exists(args.shared_cache):
        X_gen = np.load(args.shared_cache).astype(np.float32)
    else:
        g_list = []
        for clip in gen_clips:
            for rep in range(2):
                x = clip if rep == 0 else place_in_context(clip, rng, gen_clips, rirs, augment=True)[0]
                emb = fx.embeddings(x)
                if len(emb) <= 6:
                    continue
                seq = np.concatenate([fx.init_feats[-15:], emb], axis=0)
                w = np.lib.stride_tricks.sliding_window_view(seq, (16, 96)).reshape(len(emb), 16, 96)
                g_list.append(w[5:])
        for kind in ("white", "pink", "brown", "babble"):
            for _ in range(8):
                n = make_noise(rng, 16000 * 6, kind, gen_clips) * rng.uniform(0.002, 0.25)
                emb = fx.embeddings(n)
                seq = np.concatenate([fx.init_feats[-15:], emb], axis=0)
                g_list.append(np.lib.stride_tricks.sliding_window_view(seq, (16, 96)).reshape(len(emb), 16, 96)[5:])
        X_gen = np.concatenate(g_list, axis=0).astype(np.float16)
        if args.shared_cache:
            np.save(args.shared_cache, X_gen)
        X_gen = X_gen.astype(np.float32)

    h_list = []
    for clip in hard_clips:
        for rep in range(4):
            full, _ = place_in_context(clip, rng, gen_clips, rirs, augment=(rep >= 1))
            emb = fx.embeddings(full)
            if len(emb) <= 6:
                continue
            seq = np.concatenate([fx.init_feats[-15:], emb], axis=0)
            h_list.append(np.lib.stride_tricks.sliding_window_view(seq, (16, 96)).reshape(len(emb), 16, 96)[5:])
    X_hard = np.concatenate(h_list, axis=0).astype(np.float32) if h_list else np.zeros((0, 16, 96), dtype=np.float32)
    X_pos = np.stack(pos_wins, axis=0).astype(np.float32)
    X_early = np.stack(early_wins, axis=0).astype(np.float32) if early_wins else np.zeros((0, 16, 96), dtype=np.float32)
    feat_sec = time.time() - t0
    print(f"Features built in {feat_sec:.1f}s: pos={len(X_pos)} hard={len(X_hard)} early={len(X_early)} gen={len(X_gen)}")

    t1 = time.time()
    mx.random.seed(args.seed)
    model = WakeMLP(in_dim=1536, hidden=args.hidden, dropout=0.35)
    mx.eval(model.parameters())
    X_neg = np.concatenate([X_gen, X_hard, X_early], axis=0)

    def loss_fn(m, x, y, w):
        logits = m(x)
        y_s = y * 0.98 + 0.01
        return mx.mean((mx.maximum(logits, 0) - logits * y_s + mx.log(1 + mx.exp(-mx.abs(logits)))) * w)

    loss_and_grad = nn.value_and_grad(model, loss_fn)

    def run_epochs(neg_w, epochs, lr_init, batch_size=256):
        opt = optim.AdamW(learning_rate=lr_init, weight_decay=5e-2)
        n_pos, n_neg = len(X_pos), len(X_neg)
        for ep in range(epochs):
            opt.learning_rate = lr_init * 0.5 * (1 + math.cos(math.pi * ep / max(1, epochs)))
            model.train()
            p = neg_w / neg_w.sum()
            ns = min(n_neg, n_pos * 8)
            idx = rng.choice(n_neg, size=ns, replace=(ns > n_neg), p=p)
            X_ep = np.concatenate([X_pos, X_neg[idx]], axis=0)
            y_ep = np.concatenate([np.ones(n_pos, dtype=np.float32), np.zeros(ns, dtype=np.float32)])
            w_ep = np.concatenate([np.ones(n_pos, dtype=np.float32), np.full(ns, 4.0, dtype=np.float32)])
            perm = rng.permutation(len(X_ep))
            X_ep, y_ep, w_ep = X_ep[perm], y_ep[perm], w_ep[perm]
            for b0 in range(0, len(X_ep), batch_size):
                xb_np = X_ep[b0 : b0 + batch_size]
                xb = mx.array(xb_np) + mx.random.normal(xb_np.shape) * 0.03
                loss, grads = loss_and_grad(
                    model, xb, mx.array(y_ep[b0 : b0 + batch_size]), mx.array(w_ep[b0 : b0 + batch_size])
                )
                opt.update(model, grads)
                mx.eval(model.parameters(), opt.state, loss)

    base_w = np.ones(len(X_neg), dtype=np.float64)
    base_w[len(X_gen) : len(X_gen) + len(X_hard)] = 3.0
    base_w[len(X_gen) + len(X_hard) :] = 2.0
    run_epochs(base_w, epochs=18, lr_init=1.5e-3)

    model.eval()
    neg_sc = np.empty(len(X_neg), dtype=np.float32)
    for b0 in range(0, len(X_neg), 4096):
        b1 = min(len(X_neg), b0 + 4096)
        neg_sc[b0:b1] = np.array(mx.sigmoid(model(mx.array(X_neg[b0:b1]))), dtype=np.float32)
    mined_w = base_w.copy()
    mined_w[neg_sc > 0.05] *= 10.0
    mined_w[neg_sc > 0.25] *= 5.0
    run_epochs(mined_w, epochs=14, lr_init=4e-4)

    train_sec = time.time() - t1
    export_onnx(model, args.out)
    print(f"Trained MLX head in {train_sec:.2f}s -> exported {args.out} ({os.path.getsize(args.out)/1024:.1f} KB)")


if __name__ == "__main__":
    main()
