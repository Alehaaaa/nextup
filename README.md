# Nextup X-Ray data

Static X-Ray files read by the Nextup app (`XRayClient` in NextupKit). One JSON file per movie, named by IMDb id:

- `v1/index.json`: the IMDb ids that have X-Ray.
- `v1/movie/<imdb>.json`: `cast` (IMDb name id, name, character), `scenes` as `[startMs, endMs, [[castIndex, firstSeenMs], ...]]` on Amazon's timeline, `runtime` (ms), and `cues`: the start and end (ms) of Amazon's spoken subtitle lines, timing only, which the app uses to line any other release up with Amazon's timeline.

## Source and licence

Built with `tools/build_xray.py` from the dataset **"Scene-level movie data from Amazon X-Ray in the US market combined with IMDb"** (Scientific Data 13:275, 2026; Zenodo, [doi:10.5281/zenodo.17659734](https://doi.org/10.5281/zenodo.17659734)), collected with [xray-collector](https://github.com/safal312/xray-collector). The dataset is licensed under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/); these files are a reduced, reformatted derivative under the same licence. It covers 3,265 movies on Amazon Prime Video US (collected in 2023).

The builder needs `ftfy` (`pip install ftfy`) to repair the source CSVs' double-encoded accents.

```
python3 tools/build_xray.py <unzipped dataset folder> v1
```
