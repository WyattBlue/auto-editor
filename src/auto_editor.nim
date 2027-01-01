## auto-editor as a library: decide an edit, then export it.
##
##   let e = makeEdit(["example.mp4"], audioMethod(threshold = 0.04))
##   defer: e.close()
##   e.write(exPremiere, "example.xml")
##   e.render("example_ALTERED.mp4")

import ./[conductor, editexpr, job, log, timeline]

export Edit, makeEdit, write, render, close, timeline, TimelineExport
export editexpr, job
export EditOptions, RenderOptions, Mux, SetAction, VideoSettings, AudioSettings, Scale,
  ScaleAlgo, ColorRange, ColorSpace, ExportKind
