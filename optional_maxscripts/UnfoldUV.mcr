/*
    Unfold UV - toolbar button registration only.

    Put this in <user macros> and the button appears under
    Customize -> Customize User Interface -> Category "TEST".

    This file contains NOTHING but the macroScript. An earlier release shipped a
    .mcr that was a byte-for-byte copy of the .ms, development auto-open block
    included, so the tool opened by itself whenever Max evaluated the macros
    folder. Do not merge the tool back into this file.

    It supersedes Rotate_UV_PRO_NATIVE_UNFOLD_V2.mcr, which looks only for
    Rotate_UV_PRO_NATIVE_UNFOLD_V2.ms and therefore cannot find the current
    script. Delete that older .mcr, or both buttons will appear and one of them
    will fail.

    Requirements:
      - Unfold_UV.mse or Unfold_UV.ms on the script path (or run it once).
      - RotateUV_AutoSeam.exe beside that file, or in <scripts>\UnfoldUV\.
      - 3ds Max 2022.2+ for native Unfold3D; 2026/2027 are the target versions.
*/

macroScript UnfoldUV
category:"TEST"
tooltip:"Unfold UV"
buttonText:"Unfold UV"
autoUndoEnabled:false
(
    local opener = undefined
    try(opener = RotateUV_Open)catch(opener = undefined)

    if opener == undefined do
    (
        -- Not evaluated yet this session: find the tool and load it.
        -- Encrypted first, so a leftover editable copy never shadows the
        -- installed .mse. Within each kind, the UnfoldUV subfolder wins over
        -- the bare scripts folder.
        local names = #("Unfold_UV.mse", "Unfold_UV.ms")
        local roots = #()
        try(append roots ((getDir #userScripts) + "\\UnfoldUV\\"))catch()
        try(append roots ((getDir #scripts) + "\\UnfoldUV\\"))catch()
        try(append roots ((getDir #userScripts) + "\\"))catch()
        try(append roots ((getDir #scripts) + "\\"))catch()

        local loaded = false
        for n in names while not loaded do
        (
            for r in roots while not loaded do
            (
                local c = r + n
                if doesFileExist c do
                (
                    try(fileIn c; loaded = true)catch(loaded = false)
                )
            )
        )
        try(opener = RotateUV_Open)catch(opener = undefined)

        if opener == undefined do
        (
            messageBox "Unfold_UV.mse / Unfold_UV.ms was not found on the script path.\n\nRun Install_UnfoldUV.ms once (Scripting > Run Script), or put the file in your scripts folder." \
                title:"Unfold UV"
        )
    )

    if opener != undefined do opener()
)
