// Toon / cel shader (12.2.0 beta 75). Light cut into 3 bands, a small hard highlight, a rim light and a dark fake outline.
// Put it on an object: "material": { "shader": "shaders/toon.frag" }. No picture reads, no loops, no pow: cheap on the Redmi 9C.

vec3 shadeLight(vec3 base, vec3 normal, vec3 view, vec3 light, vec3 lightColor, float atten) {
  float nl = dot(normal, light);
  // 3 bands: dark (0), middle (0.6), bright (1.0), with a very short smooth edge so the band lines do not crawl
  float band = 0.6 * smoothstep(0.10, 0.16, nl) + 0.4 * smoothstep(0.50, 0.56, nl);
  float spot = smoothstep(0.965, 0.975, dot(normal, normalize(light + view))) * step(0.0, nl);
  return (base * band + vec3(spot * 0.25)) * lightColor * atten;
}

vec3 shadeFinish(vec3 base, vec3 lit, vec3 normal, vec3 view, float time) {
  float edgeness = 1.0 - max(dot(normal, view), 0.0);
  float rim = smoothstep(0.62, 0.70, edgeness);   // light band along the edge
  float line = smoothstep(0.90, 0.95, edgeness);  // thin dark band at the very edge = fake outline
  return mix(lit + base * rim * 0.35, vec3(0.03), line);
}
