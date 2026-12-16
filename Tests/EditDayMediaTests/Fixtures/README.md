# Fixtures

`rotated.mp4`: 1 s, 64x36 H.264 + mono AAC, display matrix rotation -90 (ffprobe convention).

Recipe:

```sh
ffmpeg -f lavfi -i testsrc=size=64x36:rate=30:duration=1 \
  -f lavfi -i sine=frequency=440:sample_rate=44100:duration=1 -ac 1 \
  -c:v libx264 -preset veryslow -crf 35 -pix_fmt yuv420p -c:a aac -b:a 32k -shortest in.mp4
ffmpeg -display_rotation -90 -i in.mp4 -c copy rotated.mp4
ffprobe -v error -show_entries stream_side_data=rotation -of compact rotated.mp4   # rotation=-90
```

`still64.png`: 64x64 RGB, blue (0x2040C0) with a centered 32x32 white square (cutaway still + slow-push tests).

```sh
ffmpeg -f lavfi -i color=c=0x2040C0:s=64x64 -vf "drawbox=x=16:y=16:w=32:h=32:color=white:t=fill" \
  -frames:v 1 -pix_fmt rgb24 still64.png
```
