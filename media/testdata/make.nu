#!/usr/bin/env nu
# Makes images/, the files the decoder's tests read, with ImageMagick, cwebp and sips. They're in the
# repo, and only have to be made again to add one: then write ../testdata/images.txt again too.

const HERE = path self .
const P3 = "/System/Library/ColorSync/Profiles/Display P3.icc"

# A JPEG with an EXIF orientation, 1 to 8, which ImageMagick doesn't write.
def oriented [from: path, orientation: int, to: path] {
    let jpeg = open --raw $from | into binary
    let exif = (0x[FF E1 00 22 45 78 69 66 00 00 49 49 2A 00 08 00 00 00 01 00 12 01 03 00 01 00 00 00]
        | bytes build $in ($orientation | into binary | bytes at 0..0) 0x[00 00 00 00 00 00 00])
    bytes build ($jpeg | bytes at 0..1) $exif ($jpeg | bytes at 2..) | save --raw --force $to
}

def main [] {
    let out = $HERE | path join images
    mkdir $out
    cd $out
    let photo = [-seed 7 -size 200x150 "plasma:tomato-steelblue" -fill white -draw "rectangle 10,10 60,30" -fill black -draw "circle 150,100 170,110" -blur 0x2 -depth 8]
    let clear = [-size 90x70 "radial-gradient:rgba(255,80,0,1)-rgba(0,80,255,0)"]

    ^magick ...$photo -strip rgb.png
    ^magick ...$photo -strip -colors 16 -type Palette palette.png
    ^magick ...$photo -strip -colorspace Gray gray.png
    ^magick -size 60x40 "gradient:red-blue" -strip -depth 16 PNG48:deep.png
    ^magick ...$photo -strip -resize 30% -units PixelsPerInch -density 144 dpi_2x.png
    ^magick ...$photo -strip -resize 30% -units PixelsPerInch -density 216 dpi_3x.png
    ^magick ...$clear -strip alpha.png
    ^magick -size 1x1 "xc:rgba(10,200,30,0.5)" -strip pixel.png
    ^magick -size 1x300 "gradient:red-lime" -strip tall.png
    ^magick -size 300x1 "gradient:red-lime" -strip wide.png
    ^magick -size 9000x40 -define gradient:direction=east "gradient:navy-gold" -strip -depth 8 wider_than_max.png

    ^magick ...$photo -strip -quality 85 photo.jpg
    ^magick ...$photo -strip -colorspace Gray -quality 85 gray.jpg
    ^magick ...$photo -strip -colorspace CMYK -quality 85 cmyk.jpg
    ^magick ...$photo -strip -interlace JPEG -quality 85 progressive.jpg
    ^magick -size 3000x2000 "gradient:orange-purple" -strip -quality 60 big.jpg
    ^sips --matchTo $P3 photo.jpg --out p3.jpg | ignore
    for orientation in 1..8 { oriented photo.jpg $orientation $"orientation_($orientation).jpg" }

    ^cwebp -quiet -q 80 rgb.png -o lossy.webp
    ^cwebp -quiet -q 80 alpha.png -o lossy_alpha.webp
    ^cwebp -quiet -lossless alpha.png -o lossless_alpha.webp
    ^magick -delay 10 -size 40x30 "xc:red" "xc:green" "xc:blue" -loop 0 animated.gif
    ^magick -size 40x30 "xc:none" -fill orange -draw "circle 20,15 30,15" clear.gif

    ^sips -s format heic photo.jpg --out photo.heic | ignore
    ^sips -s format tiff alpha.png --out alpha.tiff | ignore
    ^sips -s format bmp rgb.png --out rgb.bmp | ignore
    ^magick ...$clear -resize 32x32! -strip icon.ico

    let png = open --raw rgb.png | into binary
    let jpeg = open --raw photo.jpg | into binary
    let webp = open --raw lossy.webp | into binary
    $png | bytes at 0..(($png | bytes length) // 2) | save --raw --force broken_half.png
    $png | bytes at 0..40 | save --raw --force broken_head.png
    $jpeg | bytes at 0..(($jpeg | bytes length) // 2) | save --raw --force broken_half.jpg
    $jpeg | bytes at 0..100 | save --raw --force broken_head.jpg
    $webp | bytes at 0..(($webp | bytes length) // 2) | save --raw --force broken_half.webp
    "Not an image at all." | save --force broken_text.png
    "" | save --force broken_empty.png

    '<svg xmlns="http://www.w3.org/2000/svg" width="80" height="40" viewBox="0 0 80 40"><defs><linearGradient id="g"><stop stop-color="#f40"/><stop offset="1" stop-color="#06f" stop-opacity="0.2"/></linearGradient></defs><rect width="80" height="40" rx="9" fill="url(#g)"/><circle cx="20" cy="20" r="11.5" fill="currentColor"/><path d="M40 8 L70 32" stroke="currentColor" stroke-width="3"/></svg>' | save --force drawing.svg
    '<?xml version="1.0"?><!DOCTYPE svg><!-- <svg width="3"> --><svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 48"><path fill="#0a7" d="M2 2h20v44H2z"/><path fill="#fff8" d="M6 6h12v12H6z"/></svg>' | save --force icon.svg
    '<svg xmlns="http://www.w3.org/2000/svg" width="99999999" height="30"><rect width="100%" height="100%" fill="#345"/></svg>' | save --force huge.svg
    '<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"><rect' | save --force broken.svg
}
