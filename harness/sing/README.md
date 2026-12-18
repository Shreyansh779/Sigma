# Sing

Sing turns a song's vocals down, anywhere from 20 to 100 %, while Spotify plays it, from the
redesigned player's lyrics. The vocals are separated on the iPhone by a Core ML export of
Mel-Band RoFormer; no audio leaves the phone. It needs iOS 27.

## The model

The separator is Mel-Band RoFormer with the pinned third-party checkpoint below, exported by
`export_coreml.py` as the model's spectral core alone (`SepCore` of the pinned conversion).

The export uses mixed precision: normalization, its denominator replication, attention, softmax
and matrix products stay FP32 (the seven operation types in `model.json`), the rest FP16. Keeping
only normalization in FP32 failed parity, and an FP16 `tile` made silence non-finite because its
1e-12 floor rounded to zero. In the paired Mac benchmark the mixed model took 0.472–0.476 seconds
per window against 0.675–0.715 for FP32, with cosine 0.999995 and RMS ratio 0.998743 against the
reference, and peak RSS fell from about 1.91 GB to 1.52 GB. Three short corpus excerpts changed SDR
by at most 0.018 dB; silence, quiet input, a silent channel and boundary impulses stay finite, and
silence stays exactly zero. These are conversion checks, not a listening study.

## Checks

```sh
python3 harness/sing/fetch_goldens.py        # golden_raw.f32 and golden_vocals.f32 into build/goldens
```

## Exporting

`export_coreml.py` takes the pinned conversion and reference checkouts, the checkpoint, the
original golden input and a new output directory. It verifies their provenance, traces the
two-second spectral model, converts it with mixed precision, compiles it into `separator.mlmodelc`
and prints its payload hashes, which must match `export.payloadHashes` (or
`referencePayloadHashes` for `--precision float32`). Two independent exports produced identical
hashes. PyTorch 2.9 is newer than the exporter's tested 2.8, so the trace and golden checks are
required; conversion alone proves nothing.

The pinned coremltools `9.1.dev1` is not on PyPI. With the public releases, export with
`--unpinned-tools`: in a separate virtual environment, torch 2.9.0, coremltools 9.0 and numpy
below 2.3 (numpy 2.5 makes coremltools 9.0 fail on a one-element cast), plus einops 0.6.1,
beartype 0.14.1, rotary_embedding_torch 0.3.5, librosa and pyyaml. Such an export's
`weights/weight.bin` matches the pinned hash and only `model.mil` differs; on the golden window it
gave cosine 0.999995 on the CPU and 1.000000 on CPU+GPU against PyTorch.

```sh
python harness/sing/export_coreml.py zoo ref MelBandRoformer.ckpt build/goldens/golden_raw.f32 export --unpinned-tools
```

The model the app downloads is that public-tools export (`export.unpinnedPayloadHashes`).

## The model on the phone

The model is not in the IPA. In the redesigned look, **Mod Settings → Karaoke**
has Sing's switch, which puts the microphone in the player's lyrics and takes it away at once (off,
Sing does no work), and the voice model's row: Not downloaded, Downloading 43 % · 210 of 467 MB with
a bar under it and Cancel download, Checking…, Downloaded · 467 MB with Remove voice model, or
Paused / Download failed, whose tap says why. Below iOS 27 the section is a "Needs iOS 27" row.

`Shared/Sing/SGSingModel.m` downloads the five files of `separator.mlmodelc` one by one from
`https://huggingface.co/ralphguu/spotify-sing-model/resolve/main/<path>` (no archive: iOS has no public
unzip) and pins each file's size and SHA-256 in its table; nothing the server says about them is
trusted. It checks for free space first (the model plus 64 MB), asks before using a cellular or Low
Data Mode network, and otherwise keeps off them and waits for Wi-Fi. The download runs in a
background `URLSession`, so it goes on while Spotify is away; the app delegate is given
`application:handleEventsForBackgroundURLSession:completionHandler:` for it (Spotify's has none), and
a launch reconnects to a download left running by the session's identifier. Each file lands in
`Library/Application Support/Sigma/Sing/Download/`, is hashed off the main thread and named there
only if it is the pinned one; a file that is not is deleted and stops the download. Cancel keeps each
file's resume data, and Download goes on from it (a resume that fails starts that file over, once).
Once every file is in, the staged `separator.mlmodelc` becomes
`Library/Application Support/Sigma/Sing/separator.mlmodelc` in one rename, and the folder is
excluded from the iCloud backup. Remove deletes the folder and drops the warm model. The controller
loads the model from there; without it Sing is unavailable and the lyrics show no microphone.

```sh
python3 harness/sing/stage_model.py export/separator.mlmodelc build/spoti-sing
```

`stage_model.py` makes the folder to upload to the model repository, the model's files at their
paths with `NOTICE` and a model card, and prints the manifest the way the mod pins it; a new export
needs the table replaced before it ships.

## Model provenance

The full-screen view, lyrics host, header, footer, controls and hosting controller names were
verified in the user-supplied Spotify **9.1.78** IPA. No Spotify binary or lyrics are committed.

Model provenance is pinned in [the manifest](model.json):

* [Conversion](https://github.com/john-rocky/coreai-model-zoo/tree/5029e6df8100650fe175d3e276fffb0177754ca1/conversion/melband_roformer).
* [Golden input and vocals](https://huggingface.co/mlboydaisuke/MelBandRoformer-Vocal-CoreAI/tree/06f257a0d1d2ee4938595f872a23e9fc4c3fc97d), model card explicitly tagged MIT.
* [Checkpoint](https://huggingface.co/KimberleyJSN/melbandroformer/tree/ac9b0614ab3cd7f77219e18ba494dfd93956c348), weight repository explicitly tagged MIT.

Attribution: Mel-Band RoFormer by Ju-Chiang Wang, Wei-Tsung Lu and Minz Won; the vocal checkpoint
by KimberleyJensen; lucidrains' BS-RoFormer implementation; ZFTurbo training code; the conversion
by john-rocky. Model weights, compiled models and golden audio are not part of the tweak package,
and anything that ships them keeps the MIT notices in `NOTICE`.
