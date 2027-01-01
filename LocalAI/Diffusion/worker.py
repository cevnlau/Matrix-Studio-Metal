"""One offline SD 1.5 job for MSM. Run with an isolated Python (-I -u).

Model paths are data only. No serialized Python objects, checkpoint conversion,
dynamic pipeline/tokenizer resolution, user plugins, or network fallbacks.
"""

import json
import math
import os
from pathlib import Path
import signal
import sys


class JobError(Exception):
    pass


def require(condition, message):
    if not condition:
        raise JobError(message)


def emit(event, **payload):
    line = json.dumps({"event": event, **payload}, ensure_ascii=False, allow_nan=False)
    sys.__stdout__.buffer.write((line + "\n").encode("utf-8", "replace"))
    sys.__stdout__.buffer.flush()


def status(message):
    emit("status", message=message)


def trace(step, role, tensor, sample=None):
    # Report the full batch shape. For CFG text inputs the positive row is
    # second, so take its first eight entries instead of the negative prompt.
    if sample is None:
        sample = tensor.reshape(-1)[:8].tolist()
    values = [float(value) for value in sample]
    require(len(values) == 8 and all(map(math.isfinite, values)), f"{role} 节点读数异常。")
    emit("trace", step=step, role=role, shape=" × ".join(map(str, tensor.shape)), values=values)


def absolute(value, label):
    require(isinstance(value, str) and "\0" not in value and Path(value).is_absolute(),
            f"{label}需要本机绝对路径。")
    return Path(value)


def request():
    raw = sys.stdin.buffer.readline(65537)
    require(0 < len(raw) <= 65536, "请求为空或超过 64 KiB。")
    job = json.loads(raw.decode("utf-8"))
    require(isinstance(job, dict) and job.get("action") in ("inspect", "run"), "无法识别扩散请求。")
    job["model"] = absolute(job.get("model"), "模型")
    require(job["model"].is_dir(), "请选择 SD 1.5 的 Diffusers 目录，单文件权重不受支持。")
    require(job.setdefault("device", "auto") in ("auto", "cpu", "mps"), "设备仅支持 auto、cpu 或 mps。")
    if job["action"] == "run":
        for key, label, low, high in (("steps", "步数", 1, 50), ("seed", "种子", 0, 2147483647),
                                       ("guidance", "引导强度", 0, 20), ("strength", "重绘强度", 0.01, 1)):
            value = job.get(key)
            valid = type(value) is int or (key in ("guidance", "strength") and type(value) is float)
            require(valid and low <= value <= high, f"{label}应在 {low} 到 {high} 之间。")
        for key in ("prompt", "negative"):
            value = job.setdefault(key, "")
            require(isinstance(value, str) and len(value) <= 4096 and "\0" not in value,
                    "正、负提示词各限 4096 个字符。")
        require(job["prompt"].strip(), "请输入提示词。")
        if job.get("image"):
            path = absolute(job["image"], "原图")
            require(path.is_file() and path.stat().st_size <= 64 * 1024**2,
                    "原图须为可读的本机文件，最大 64 MiB。")
            job["image"] = path
        output = absolute(job.get("output"), "预览目录")
        output.mkdir(mode=0o700, exist_ok=True)
        require(not output.is_symlink() and output.stat().st_uid == os.geteuid()
                and output.stat().st_mode & 0o077 == 0 and not any(output.iterdir()),
                "预览需要当前用户独享的空目录。")
        job["output"] = output
    return job


# Only these constants reach the constructors, never a config unpacked from disk.
TEXT = dict(vocab_size=49408, hidden_size=768, intermediate_size=3072,
            num_attention_heads=12, num_hidden_layers=12, max_position_embeddings=77,
            hidden_act="quick_gelu", layer_norm_eps=1e-5, projection_dim=768)
UNET = dict(sample_size=64, in_channels=4, out_channels=4, cross_attention_dim=768,
            block_out_channels=[320, 640, 1280, 1280], layers_per_block=2, attention_head_dim=8,
            down_block_types=["CrossAttnDownBlock2D"] * 3 + ["DownBlock2D"],
            up_block_types=["UpBlock2D"] + ["CrossAttnUpBlock2D"] * 3)
VAE = dict(sample_size=512, in_channels=3, out_channels=3, latent_channels=4,
           block_out_channels=[128, 256, 512, 512], layers_per_block=2,
           down_block_types=["DownEncoderBlock2D"] * 4, up_block_types=["UpDecoderBlock2D"] * 4)
SCALE = 0.18215
NOISE = dict(num_train_timesteps=1000, beta_start=0.00085, beta_end=0.012, beta_schedule="scaled_linear")


def model_files(folder):
    root = folder.resolve(strict=True)
    # The standard Hub cache has snapshots/<revision> pointing into ../../blobs.
    blobs = root.parent.parent / "blobs" if root.parent.name == "snapshots" else None

    def local(name, limit):
        path = (root / name).resolve()
        require(path.is_relative_to(root) or (blobs and path.parent == blobs),
                f"组件路径超出模型目录 · {name}")
        require(path.is_file() and 0 < path.stat().st_size <= limit,
                f"缺少组件或文件大小异常 · {name}")
        return path

    def config(name, required, defaults=None):
        path = local(name, 256 * 1024)
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
        except (ValueError, RecursionError) as exc:
            raise JobError(f"配置损坏 · {name}") from exc
        require(isinstance(data, dict) and not data.get("auto_map") and not data.get("custom_pipeline"),
                f"不支持自定义实现 · {name}")
        for key, value in {**required, **(defaults or {})}.items():
            if key in required or key in data:
                require(data.get(key) == value, f"与 SD 1.5 不兼容 · {name} 的 {key}")
        return data

    index = config("model_index.json", dict(_class_name="StableDiffusionPipeline",
                   tokenizer=["transformers", "CLIPTokenizer"], text_encoder=["transformers", "CLIPTextModel"],
                   unet=["diffusers", "UNet2DConditionModel"], vae=["diffusers", "AutoencoderKL"]))
    config("text_encoder/config.json", dict(**TEXT, model_type="clip_text_model"),
           dict(architectures=["CLIPTextModel"], attention_dropout=0.0))
    common = dict(act_fn="silu", norm_num_groups=32)
    config("unet/config.json", dict(**UNET, _class_name="UNet2DConditionModel"),
           dict(**common, center_input_sample=False, flip_sin_to_cos=True, freq_shift=0,
                downsample_padding=1, norm_eps=1e-5, use_linear_projection=False,
                transformer_layers_per_block=1, only_cross_attention=False, time_cond_proj_dim=None,
                addition_embed_type=None, class_embed_type=None, prediction_type="epsilon"))
    config("vae/config.json", dict(**VAE, _class_name="AutoencoderKL"),
           dict(**common, scaling_factor=SCALE, shift_factor=None, latents_mean=None, latents_std=None))
    schedule = config("scheduler/scheduler_config.json", NOISE,
                      dict(prediction_type="epsilon", trained_betas=None, rescale_betas_zero_snr=False))
    # Only the training noise schedule is reused. Sampling always uses DDIM.
    original = schedule.get("_class_name")
    require(original in ("PNDMScheduler", "DDIMScheduler", "EulerDiscreteScheduler",
                         "EulerAncestralDiscreteScheduler", "LMSDiscreteScheduler",
                         "DPMSolverMultistepScheduler", "DPMSolverSinglestepScheduler")
            and index.get("scheduler") == ["diffusers", original], "不支持此调度器或调度声明不一致。")
    paths = {"vocab": local("tokenizer/vocab.json", 4 * 1024**2),
             "merges": local("tokenizer/merges.txt", 4 * 1024**2)}
    for component, stem, mib in (("text_encoder", "model", 520), ("unet", "diffusion_pytorch_model", 3500),
                                  ("vae", "diffusion_pytorch_model", 360)):
        base = f"{component}/{stem}"
        name = base + ".safetensors"
        if not (root / name).is_file():
            name = base + ".fp16.safetensors"
            require((root / name).is_file(),
                    f"缺少 {base}.safetensors 或 .fp16.safetensors 权重。")
        paths[component] = local(name, mib * 1024**2)
    return paths


def libraries():
    os.environ.update(HF_HUB_OFFLINE="1", TRANSFORMERS_OFFLINE="1", HF_HUB_DISABLE_TELEMETRY="1",
                      HF_HUB_DISABLE_IMPLICIT_TOKEN="1", TORCH_DEVICE_BACKEND_AUTOLOAD="0",
                      USE_TF="0", USE_FLAX="0", TOKENIZERS_PARALLELISM="false")
    global torch, np, Image, ImageOps, safe_open, AutoencoderKL, DDIMScheduler, UNet2DConditionModel
    global CLIPTextConfig, CLIPTextModel, CLIPTokenizer
    try:
        import torch
        import numpy as np
        from PIL import Image, ImageOps
        from safetensors import safe_open
        from transformers import CLIPTextConfig, CLIPTextModel, CLIPTokenizer
        from diffusers import AutoencoderKL, DDIMScheduler, UNet2DConditionModel
    except Exception as exc:
        module = getattr(exc, "name", None) or type(exc).__name__
        raise JobError(f"扩散运行库无法载入（{module}），请检查独立 Python 环境和 requirements.txt。") from exc


def load_weights(component, module, path, device, dtype):
    # Early Diffusers VAEs used different names for the mid-block attention.
    aliases = {"query": "to_q", "key": "to_k", "value": "to_v", "proj_attn": "to_out.0"}
    expected = module.state_dict()
    state = {}
    try:
        with safe_open(str(path), framework="pt", device="cpu") as checkpoint:
            for name in checkpoint.keys():
                key = name
                value = checkpoint.get_tensor(name)
                if component == "text_encoder" and name == "text_model.embeddings.position_ids":
                    require(torch.equal(value, torch.arange(77).view(1, 77)), "CLIP 位置编码异常。")
                    continue
                if component == "vae" and ".mid_block.attentions.0." in key:
                    for old, new in aliases.items():
                        key = key.replace(f".{old}.", f".{new}.")
                require(key in expected and key not in state and value.shape == expected[key].shape
                        and value.dtype in (torch.float16, torch.float32),
                        f"{component} 的张量或精度不兼容 · {name[:100]}")
                state[key] = value
        require(state.keys() == expected.keys(), f"{component} 的权重不完整。")
        module.load_state_dict(state, strict=True, assign=True)
    except JobError:
        raise
    except Exception as exc:
        raise JobError(f"{component} 的 safetensors 无法读取，请检查权重内容与格式。") from exc
    return module.requires_grad_(False).eval().to(device=device, dtype=dtype)


def load_model(paths, choice):
    available = torch.backends.mps.is_available()
    require(choice != "mps" or available, "当前环境无法使用 MPS，请改用 CPU。")
    device = "mps" if available and choice != "cpu" else "cpu"
    status("正在载入 CLIP 词表与文本编码器")
    tokenizer = CLIPTokenizer(vocab_file=str(paths["vocab"]), merges_file=str(paths["merges"]),
                              model_max_length=77)
    require(tokenizer.vocab_size == 49408 and set(tokenizer.encoder.values()) == set(range(49408))
            and tokenizer.bos_token_id == 49406 and tokenizer.eos_token_id == 49407
            and len(tokenizer.bpe_ranks) == 48894, "CLIP 词表或分词合并表与 SD 1.5 不匹配。")
    # Materialize the small, nonpersistent CLIP position buffer normally. The
    # denoiser and VAE are created on meta to avoid a second full set of weights.
    text = CLIPTextModel(CLIPTextConfig(**TEXT))
    text = load_weights("text_encoder", text, paths["text_encoder"], device, torch.float32)
    status("正在载入 U-Net")
    with torch.device("meta"):
        denoiser = UNet2DConditionModel(**UNET)
        vae = AutoencoderKL(**VAE, scaling_factor=SCALE)
    precision = torch.float16 if device == "mps" else torch.float32
    denoiser = load_weights("unet", denoiser, paths["unet"], device, precision)
    status("正在载入 VAE 编解码器")
    vae = load_weights("vae", vae, paths["vae"], device, torch.float32)
    return device, tokenizer, text, denoiser, vae


def source_image(path):
    if not path:
        return None
    try:
        with Image.open(path, formats=["PNG", "JPEG", "WEBP"]) as original:
            require(original.width * original.height <= 32_000_000, "原图最多支持 3200 万像素。")
            image = ImageOps.exif_transpose(original).convert("RGB")
            image = ImageOps.fit(image, (512, 512), method=Image.Resampling.LANCZOS)
            image.info.clear()
            return image
    except JobError:
        raise
    except Exception as exc:
        raise JobError("无法解码原图，请选择有效的 PNG、JPEG 或 WebP。") from exc


def conditioning(job, tokenizer, text, denoiser):
    sequences = []
    for key, label in (("negative", "负向提示词"), ("prompt", "提示词")):
        ids = tokenizer.encode(job[key], add_special_tokens=False, verbose=False)
        require(len(ids) <= 75, f"{label}为 {len(ids)} 个 CLIP 词元，请缩短至 75 个。")
        sequences.append([tokenizer.bos_token_id, *ids] + [tokenizer.eos_token_id] * (76 - len(ids)))
    tokens = torch.tensor(sequences, dtype=torch.long, device=text.device)
    trace(0, "tokens", tokens, sequences[1][:8])
    return text(tokens).last_hidden_state.to(dtype=denoiser.dtype)


def checked(tensor, label):
    require(torch.isfinite(tensor).all().item(), f"{label}出现非有限数值，请检查模型或改用 CPU。")
    return tensor


def decoded_image(latent, vae):
    pixels = vae.decode((latent / SCALE).to(vae.device)).sample.float().cpu()
    pixels = checked(pixels, "VAE 解码")[0].permute(1, 2, 0)
    rgb = ((pixels.clamp(-1, 1) + 1) * 127.5).round().byte().numpy()
    return Image.fromarray(rgb)


def latent_image(latent):
    # HeatCache.swift value mode. All four 64×64 channels share the same peak.
    cells = latent[0].reshape(2, 2, 64, 64).permute(0, 2, 1, 3).reshape(128, 128)
    amplitude = cells.abs().double().numpy()
    brightness = 0.224 + 0.62 * np.sqrt(amplitude / max(1e-16, amplitude.max()))
    gray = np.floor(brightness * 255 + 0.5).astype(np.uint8)
    return Image.fromarray(gray).resize((512, 512), Image.Resampling.NEAREST).convert("RGB")


def render(job, image, device, tokenizer, text, denoiser, vae):
    status("正在编码正向和负向提示词")
    context = conditioning(job, tokenizer, text, denoiser)
    steps = job["steps"]
    total = steps if image is None else max(1, math.floor(steps * job["strength"] + 1e-9))
    scheduler = DDIMScheduler(**NOISE, prediction_type="epsilon", clip_sample=False,
                              set_alpha_to_one=False, steps_offset=1, timestep_spacing="leading")
    scheduler.set_timesteps(steps)
    times = scheduler.timesteps[-total:].tolist()
    rng = torch.Generator(device="cpu").manual_seed(job["seed"])

    def frame(kind, step, timestep, picture):
        name = f"{step:03d}-{kind}.png"
        # Never overwrite an existing path, and publish only closed PNG files.
        with (job["output"] / name).open("xb") as stream:
            picture.save(stream, format="PNG", compress_level=2)
        emit("frame", kind=kind, step=step, total=total, timestep=timestep, file=name)
        return name

    def noise():
        return torch.randn((1, 4, 64, 64), generator=rng, dtype=torch.float32)

    if image is not None:
        status("正在编码原图并按重绘强度加噪")
        pixels = torch.from_numpy(np.array(image)).permute(2, 0, 1).unsqueeze(0)
        posterior = vae.encode((pixels.float() / 127.5 - 1).to(device)).latent_dist
        clean = (posterior.mean.cpu() + posterior.std.cpu() * noise()) * SCALE
        initial_noise = noise()
        latent = scheduler.add_noise(clean, initial_noise, torch.tensor([times[0]]))
    else:
        status("正在从固定种子生成初始噪声")
        initial_noise = noise()
        latent = initial_noise * scheduler.init_noise_sigma

    # DDIM and the RNG stay in CPU float32. Only neural model calls need the
    # accelerator. Each estimate belongs to the evaluation of the *input* time,
    # while the updated sample belongs to the next time (or alpha[0] at exit).
    checked(latent, "初始潜变量")
    initial_image = decoded_image(latent, vae)
    # The first VAE readback has already completed the text encoder's GPU
    # work. Read only the eight positive CLIP values, once per run.
    trace(0, "text", context, context[1, 1, :8].tolist())
    if image is not None:
        trace(0, "encoded", clean)
    trace(0, "noise", initial_noise)
    trace(0, "latent", latent)
    if image is not None:
        frame("input", 0, 0, image)
    frame("decoded", 0, times[0], initial_image)
    frame("latent", 0, times[0], latent_image(latent))
    for step, t in enumerate(times, 1):
        status(f"正在去噪 · {step} / {total}")
        model_input = scheduler.scale_model_input(torch.cat([latent, latent]), t)
        model_input = model_input.to(device=device, dtype=denoiser.dtype)
        predictions = denoiser(model_input, t, encoder_hidden_states=context).sample.float().cpu()
        negative, positive = checked(predictions, "U-Net 噪声预测").chunk(2)
        guided = negative + job["guidance"] * (positive - negative)
        result = scheduler.step(guided, t, latent, eta=0.0)
        estimate = checked(result.pred_original_sample, "干净图估计")
        latent = checked(result.prev_sample, "更新后的潜变量")
        next_t = times[step] if step < total else 0
        trace(step, "epsilon", guided)
        trace(step, "clean", estimate)
        trace(step, "latent", latent)
        frame("estimate", step, t, decoded_image(estimate, vae))
        last = frame("decoded", step, next_t, decoded_image(latent, vae))
        frame("latent", step, next_t, latent_image(latent))
    emit("frame", kind="final", step=total, total=total, timestep=0, file=last)


def main():
    signal.signal(signal.SIGTERM, signal.SIG_DFL)
    os.umask(0o077)
    sys.stdout = sys.stderr  # Leave stdout exclusively to emit().
    job = request()
    status("正在检查 SD 1.5 组件与本机权重")
    paths = model_files(job["model"])
    status("正在载入离线扩散运行库")
    libraries()
    image = source_image(job.get("image")) if job["action"] == "run" else None
    with torch.no_grad():
        model = load_model(paths, job["device"])
    emit("loaded", name=job["model"].name, device=model[0])
    if job["action"] == "run":
        with torch.inference_mode():
            render(job, image, *model)
    emit("done")


if __name__ == "__main__":
    try:
        main()
    except BrokenPipeError:
        sys.exit(1)
    except Exception as error:
        if isinstance(error, JobError):
            message = str(error)
        elif isinstance(error, (ValueError, RecursionError)):
            message = "请求或模型配置无效，请检查提示词、分词文件及模型格式。"
        elif isinstance(error, OSError):
            message = f"无法读写本机文件，请检查路径、权限与剩余空间（{error.errno}）。"
        elif isinstance(error, MemoryError) or "out of memory" in str(error).lower():
            message = "扩散推理内存不足，请释放内存或改用 CPU。"
        else:
            message = f"扩散运行失败（{type(error).__name__}），请检查运行库与模型或改用 CPU。"
        emit("error", message=message)
        sys.exit(1)
