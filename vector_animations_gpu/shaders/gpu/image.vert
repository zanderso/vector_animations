in vec2 position;
in vec2 uv;

in vec4 i_xform0;
in vec4 i_xform1;

out vec2 v_uv;
out float v_alpha;

void main() {
  v_uv = uv;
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
