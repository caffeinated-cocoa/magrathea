"""Rebuild Tools/Magrathea-Retina.png (1024x1024) from App/OriginalMagrathea.png.

Local Real-ESRGAN super-resolution (BSD-3-Clause weights, ONNX, no pickle).

    python3 -m venv .build/icon-env
    .build/icon-env/bin/pip install onnxruntime 'numpy<2' pillow
    .build/icon-env/bin/python Tools/restore-icon.py
"""
import hashlib
import urllib.request
from pathlib import Path

import numpy as np
import onnxruntime as ort
from PIL import Image

ROOT = Path(__file__).resolve().parent.parent
MODELS = ROOT / ".build/icon-work/models"
WEIGHTS = {
    "x4.onnx": (
        "https://huggingface.co/SceneWorks/real-esrgan-onnx/resolve/main/real_esrgan_x4.onnx",
        "5c586662929cbc686c1a5c38d9c060dbdb4ea5863a1f7672b8c0761e6b89c033",
    ),
    "general.onnx": (
        "https://huggingface.co/Heliosoph/realesrgan-onnx/resolve/main/realesr-general-x4v3.onnx",
        "09b757accd747d7e423c1d352b3e8f23e77cc5742d04bae958d4eb8082b76fa4",
    ),
}
SIZE = 1024
SECOND_PASS = 0.65  # crispness: share of the second neural pass


def model(name):
    url, digest = WEIGHTS[name]
    path = MODELS / name
    if not path.exists():
        MODELS.mkdir(parents=True, exist_ok=True)
        urllib.request.urlretrieve(url, path)
    if hashlib.sha256(path.read_bytes()).hexdigest() != digest:
        raise SystemExit(f"checksum mismatch: {path}")
    return ort.InferenceSession(str(path), providers=["CPUExecutionProvider"])


def upscale(session, image):
    """4x an HxWx3 float image, padding to avoid border artifacts."""
    padded = np.pad(image, ((16, 16), (16, 16), (0, 0)), mode="edge")
    tensor = padded.transpose(2, 0, 1)[None].astype(np.float32)
    out = session.run(None, {session.get_inputs()[0].name: tensor})[0][0]
    return np.clip(out.transpose(1, 2, 0), 0, 1)[64:-64, 64:-64]


def resize(image):
    planes = [
        np.asarray(Image.fromarray(image[..., i].astype(np.float32)).resize((SIZE, SIZE), Image.LANCZOS))
        for i in range(image.shape[2])
    ]
    return np.clip(np.stack(planes, 2), 0, 1)


def bleed(rgb, alpha):
    """Extend edge colour into transparent pixels so no dark fringe is upscaled."""
    shadow = (alpha > 0) & (rgb.max(2) == 0)  # the drop shadow is pure black
    known = (alpha > 0.6) | shadow
    colour = np.where(known[..., None], rgb, 0)
    height, width = alpha.shape
    while not known.all():
        c = np.pad(colour * known[..., None], ((1, 1), (1, 1), (0, 0)))
        k = np.pad(known.astype(float), 1)
        total, count = np.zeros_like(colour), np.zeros(alpha.shape)
        for y in range(3):
            for x in range(3):
                total += c[y:y + height, x:x + width]
                count += k[y:y + height, x:x + width]
        new = ~known & (count > 0)
        colour[new] = total[new] / count[new][:, None]
        known |= new
    return np.where(((alpha > 0.05) | shadow)[..., None], rgb, colour)


def main():
    source = np.asarray(Image.open(ROOT / "App/OriginalMagrathea.png").convert("RGBA"), np.float32) / 255
    alpha = source[..., 3]
    x4, general = model("x4.onnx"), model("general.onnx")

    results = []
    for image in (bleed(source[..., :3], alpha), np.repeat(alpha[..., None], 3, 2)):
        first = upscale(x4, image)
        second = upscale(general, first)
        results.append((1 - SECOND_PASS) * resize(first) + SECOND_PASS * resize(second))

    rgb, matte = results[0], results[1].mean(2)
    # Drop faint ringing outside the silhouette and keep the interior fully opaque.
    matte = np.clip((matte - 0.008) / (0.992 - 0.008), 0, 1)
    out = np.dstack([rgb, matte])
    out = (out * 255 + 0.5).astype(np.uint8)
    out[out[..., 3] == 0] = 0
    Image.fromarray(out).save(ROOT / "Tools/Magrathea-Retina.png", optimize=True)


if __name__ == "__main__":
    main()
