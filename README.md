# 3Dvizor

Shows 3D models and converts them.

[Live web version](https://3dvizor.pages.dev)

<p align="center"><img src="3dvizor.png" width="640" height="400" alt="A blue spaceship in 3Dvizor"></p>

Made with the Zig engine of [Basicz](https://github.com/zigdos/basicz); runs on Linux, macOS, Windows, and ZDOS (and the BSDs, built there), and in a browser.

## Formats

| Format           |  Open |  Save | Textures | Animation |
| ---------------- |  :-:  |  :-:  |   :-:    |    :-:    |
| DirectX `.x`     |  [•]  |  [•]  |   [•]    |    [•]    |
| 3D Studio `.3ds` |  [•]  |  [•]  |   [•]    |    [•]    |
| Wavefront `.obj` |  [•]  |  [•]  |   [•]    |     -     |
| STL `.stl`       |  [•]  |  [•]  |    -     |     -     |
| glTF 2 `.glb`    |  [•]  |  [•]  |   [•]    |    [•]    |
| glTF 2 `.gltf`   |  [•]  |  [•]  |   [•]    |    [•]    |

`.x` and `.stl` can be text or binary; STL is saved as binary. `.obj` has its materials in `.mtl`. `.glb` is one file, textures and all; `.gltf` has a `.bin` and its textures beside it. More is in [What is kept](#what-is-kept).

## Build

Zig 0.14.1, with Basicz in `../basicz` and, for ZDOS, its sources in `../zdos`:

    zig build            every system, into build/
    zig build native     only the current system: build/3Dvizor
    zig build zdos       3DVIZOR.APP for every processor
    zig build web        a web page, in build/web/
    zig build web-run    the same, shown at http://localhost:8080
    zig build dist       packages to publish, in dist/, with the licenses
    zig build test       tries the converter
    ./install-zdos.sh    3DVIZOR.APP into the next ZDOS image, with its icon
                         (only for some: ./install-zdos.sh x86_64 metal-arm64)
    ./install-linux.sh   installs it for the current user, in the menu with its icon

The icon is in `icon/`; `make.py` there draws it again if it is changed.

### Tests

`zig build test` runs without any files. To also take real models to every format and back:

    3DVIZOR_MODELS=folder zig build test

And to see that the same animated model moves alike in both formats, a folder with each `.3ds` and its `.x` made by another converter:

    3DVIZOR_TWINS=folder zig build test

## Use

    3Dvizor                       begins empty
    3Dvizor MODEL                 shows it
    3Dvizor MODEL OUTPUT.glb      only converts it, to what the name ends in

| Key | Action |
|---|---|
| Drag with the left or right button, arrow keys | turn round the middle of the model, any way you drag; zoomed in, round the point under the pointer |
| Drag with the middle button, or Shift | move |
| Wheel | zoom in and out, at the pointer |
| Two fingers on a touchpad; with Shift; with Ctrl (not on ZDOS) | move; turn; zoom |
| Pinch (not on ZDOS) | zoom |
| Click a part | choose it |
| Double-click a part, `F` | go to it: a head, a hand |
| Home, Fit | see all of the model |
| Axes in the corner | look along one |
| Ctrl+O, Ctrl+S | open, save as |
| `W`, `B` | wires; both sides of triangles, or only the front |
| `L`, `H` | the list of parts; hide the chosen one |
| Space | play or stop the animation |
| Ctrl with `+`, `-`, `0` | a larger or smaller interface; as the system has it |
| Esc | choose nothing; close a dialog |

With **Move** on, a plain drag moves too. In the list of parts, the eye hides one, and **Show hidden** brings them all back (only in the view: they are saved all the same).

**Save as** has a folder, a name, and a format. It begins beside the model, or where the last one was saved, if that was elsewhere; it can copy the textures there too, and asks before it replaces a file. **Open** begins in the folder of the last model, also the next time the program starts. (In a browser both are different: see [below](#in-a-browser).)

**Settings** has the background color, the color and strength of the light and where it comes from (over the shoulder, the camera, the top, or the front of the model), and the color and strength of the ambient light. They change only the view, not what is saved. **Interface size** there makes the text and buttons larger or smaller; **Auto** is the scale of the system (under Wine, the one set in `winecfg`). All are kept for the next time.

Converting from the command line needs a screen too, as the engine opens one: on ZDOS its GUI (ZWIN).

Textures are looked for beside the model, and those of `.obj` and `.gltf` also in the folders they name. Converted files name the same textures, so keep them in the same folder. Textures inside a `.glb` are written beside the model when it is saved in another format; those with no name get the name of the model.

## In a browser

`build/web/` is the whole site: static files, with nothing that runs on the server. It needs a browser with WebAssembly and shared memory (Chrome, Edge, Firefox, or Safari of the last years), and draws with WebGL 2, or with the processor where there is none (`?gl=0` after the address does that, too).

**Open** asks for files: choose the model and its textures together. Or drop them on the page, or a whole folder. If textures are missing, a message names them; open only those and they are added to the model. If there are several models, a list asks which. **Save as** downloads the model, or a `.zip` if it has more than one file. Models are never sent anywhere: all of it happens in the browser. **Settings** are kept there too. Two fingers on a touchscreen move and zoom.

Can work on Cloudflare Pages. Another server must send the two `Cross-Origin` headers in the file `_headers`, over https.

## What is kept

Saving in the format the model already has copies the file as it is. Into another format go the triangles, normals, texture coordinates, materials, texture names, object names, and the animation of whole parts: how they move, turn, and change size. (`.obj` has no animation; `.stl` has only triangles.) `.x` and `.obj` get flat areas as polygons, not triangles. Axes and triangle order are changed to suit.

Parts in parts are flattened: each goes where it stands, and has its whole movement in its own keys. The helper objects of 3D Studio (`$$$DUMMY`, only a name and a box) count for that movement, but are never written.

Left out (a message says so when saving): animation by bones or of single points, skin weights, vertex colors, textures other than color, lights, and cameras.

`.3ds` itself has limits:

- Object names have 10 characters and material names 16; longer ones are cut and kept different.
- An object has at most 65535 points; larger ones are split.
- Keys of an animation are at whole frames, 30 a second, with straight movement between them. At the frames it is exact; between two, a fast limb can be a little off its arc.
- It has no normals, only smoothing groups. They are worked out from the normals, so shading can differ a little on some models.

The others:

- `.obj` doesn't say which way is up; it is taken as Y. `.stl` is taken as Z up, as CAD programs have it.
- `.stl` has no usable normals. They are made from the shape: edges sharper than 30 degrees stay sharp.
- glTF only takes `.png` and `.jpg` textures; others (`.bmp`, `.tga`, `.dds`) are written as `.png`.
- A glTF model with bones is shown at rest, without its movement. If a file has several animations of the same parts, the first is taken.
- glTF files compressed with Draco or Meshopt can't be opened, and WebP or KTX2 textures aren't shown.