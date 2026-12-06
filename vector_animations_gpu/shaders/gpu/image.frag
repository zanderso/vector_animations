uniform sampler2D img_tex;

in vec2 v_uv;
in float v_alpha;

out vec4 frag_color;

void main() {
  vec4 tex = texture(img_tex, v_uv);
  // Embedded images uploaded via Texture.overwrite / Texture.fromImage are
  // premultiplied RGBA; scale all 4 channels by instance alpha.
  frag_color = tex * clamp(v_alpha, 0.0, 1.0);
}
