// The boundary: this module sees the config and the geometry (`Config`, `Layout`, `Strip`,
// `LayoutMetrics`) and never the reducer, so it may not name `Engine`, `State`, `Event`, `Effect` or
// `Command`. `Vocabulary` and `Verb` may cross: a binding's words reach the draft as a `String`, and
// only the schema, in another module, makes one a `Command`.
