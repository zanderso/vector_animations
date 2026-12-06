in vec2 position;
in vec2 offset_dir;
in vec4 arc_info; // (normArc [0..1], rawArc, normDenom, isClosed)

in vec4 i_xform0;
in vec4 i_xform1;
in vec4 i_color;
in vec4 i_grad;
in vec4 i_trim;
in vec4 i_meta;

out vec2 v_local_pos;
out vec2 v_offset;
out vec4 v_arc;
out vec4 v_color;
out vec4 v_grad;
out vec4 v_trim;
out vec4 v_meta;
out float v_alpha;

void main() {
  if (i_xform0.w <= 0.0) {
    gl_Position = vec4(2.0, 2.0, 0.0, 1.0);
    v_local_pos = vec2(0.0);
    v_offset = vec2(0.0);
    v_arc = vec4(0.0);
    v_color = vec4(0.0);
    v_grad = vec4(0.0);
    v_trim = vec4(0.0);
    v_meta = vec4(-1.0, 0.0, 0.0, 0.0);
    v_alpha = 0.0;
    return;
  }
  vec2 scaledOff = offset_dir * i_xform1.w;
  vec2 localPos = position + scaledOff;
  v_local_pos = localPos;
  v_offset = scaledOff;
  v_arc = arc_info;
  v_color = i_color;
  v_grad = i_grad;
  v_trim = i_trim;
  v_meta = i_meta;
  v_alpha = i_xform0.w;
  vec2 ndc = vec2(
      dot(i_xform0.xy, localPos) + i_xform0.z,
      dot(i_xform1.xy, localPos) + i_xform1.z);
  gl_Position = vec4(ndc, 0.0, 1.0);
}
