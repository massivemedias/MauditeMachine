# Banc du moteur IA : 20 s de son synthétique (kick, charley, basse, nappe), isolation, contrôles.
import array, math, os, random, subprocess, sys, time
binary, model, work = sys.argv[1], sys.argv[2], sys.argv[3]
os.makedirs(work, exist_ok=True)
sr, sec = 44100, 20
n = sr * sec
random.seed(1)
buf = array.array('f', [0.0]) * (2 * n)
beat = int(sr * 60 / 124)
for i in range(n):
    t = i / sr
    k = i % beat
    kick = 0.8 * math.sin(2 * math.pi * (50 + 120 * math.exp(-k / 600)) * k / sr) * math.exp(-k / 6000)
    h = (i + beat // 2) % beat
    hat = (random.random() * 2 - 1) * 0.15 * math.exp(-h / 400)
    bass = 0.25 * math.sin(2 * math.pi * 55 * t) * (1 if (i // (beat // 2)) % 2 else 0.3)
    pad = 0.1 * (math.sin(2 * math.pi * 440 * t) + math.sin(2 * math.pi * 554.4 * t + 0.3))
    buf[2 * i] = kick + hat + bass + pad * 1.2
    buf[2 * i + 1] = kick + hat * 0.7 + bass + pad * 0.8
src = os.path.join(work, "in.f32")
with open(src, "wb") as f:
    buf.tofile(f)
t0 = time.time()
r = subprocess.run([binary, model, src, work, "3"], capture_output=True, text=True,
                   env=dict(os.environ, VECLIB_MAXIMUM_THREADS="1"))
dt = time.time() - t0
print(r.stdout.strip().splitlines()[-3:], r.stderr[-500:])
assert r.returncode == 0, "tuner-demucs a échoué"
total = array.array('f', [0.0]) * (2 * n)
energies = {}
for name in ["drums", "bass", "other", "vocals"]:
    a = array.array('f')
    with open(os.path.join(work, name + ".f32"), "rb") as f:
        a.fromfile(f, 2 * n)
    energies[name] = sum(x * x for x in a[::50])
    for j in range(0, 2 * n, 50):
        total[j] += a[j]
err = sum((total[j] - buf[j]) ** 2 for j in range(0, 2 * n, 50))
ref = sum(buf[j] ** 2 for j in range(0, 2 * n, 50))
print(f"durée {dt:.1f} s pour {sec} s de son, écart somme/original {math.sqrt(err / ref):.3f}, énergies {energies}")
assert math.sqrt(err / ref) < 0.35, "la somme des parties ne redonne pas le son"
assert energies["drums"] > energies["vocals"], "la rythmique devrait dominer"
print("OK")
