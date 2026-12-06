in vec2 position;

// Per-instance attributes (slot 1, stride 96)
in vec4 i_xform0;
in vec4 i_xform1;
in vec4 i_color;
in vec4 i_grad;
in vec4 i_meta;

out vec2 v_local_pos;
out vec4 v_color;
out vec4 v_grad;
out vec4 v_meta;
out float v_alpha;

void main() {
  v_local_pos = position;
  v_color = i_color;
  v_grad = i_grad;
  v_meta = i_meta;
  v_alpha = i_xform0.w;
  if (i_xform0.w <= 0.0) {
    gl_Position = vec4(2.0, 2.0, 0.0, 1.0);
    return;
  }
  vec2 ndc = vec2(
      dot(i_xform0.xy, position) + i_xform0.z,
      dot(i_xform1.xy, position) + i_xform1.z);
  gl_Position = vec4(ndc, 0.0, 1.0);
}
