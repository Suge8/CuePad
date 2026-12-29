/// 离开时没能存下的字，和它是从哪一版改起的：再打开时接着存，中间别处改过的照样合（`CardEditing`）。
struct UnsavedBody {
    let text: String
    let base: String
}
