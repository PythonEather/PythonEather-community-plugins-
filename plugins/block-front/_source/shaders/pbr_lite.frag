// PBR-lite (12.2.0 beta 75). Metallic and roughness as two numbers, GGX highlight, Schlick Fresnel, and a fake environment from the scene's sky and ground colours.
// Change kMetallic and kRoughness (0 to 1) per file. One file = one material.
// Normal map: name a picture in the material ("normalMap": "textures/brick_n.png", OpenGL style, green up). The line below asks the engine to use it.
// Environment: name a picture in the material ("envMap": "textures/sky.png"): 2:1 with the sky at the top, or a cube map as a 6:1 strip or a 4:3 cross. Without one the engine's sky / ground gradient is used, so it is flat.
// kb: normalmap

const float kMetallic = 0.6;
const float kRoughness = 0.35;

vec3 shadeLight(vec3 base, vec3 normal, vec3 view, vec3 light, vec3 lightColor, float atten) {
  float nl = max(dot(normal, light), 0.0);
  if (nl <= 0.0) return vec3(0.0);
  vec3 H = normalize(light + view);
  float nh = max(dot(normal, H), 0.0);
  float vh = max(dot(view, H), 0.0);
  float a = max(kRoughness, 0.08);
  a = a * a;
  float a2 = a * a;
  float d = nh * nh * (a2 - 1.0) + 1.0;
  float D = a2 / (d * d + 0.0001);                          // GGX, written without the 1/pi so it matches the engine's light scale
  vec3 F0 = mix(vec3(0.04), base, kMetallic);
  float f = 1.0 - vh;
  f = f * f * f * f * f;                                    // Schlick (1 - vh)^5 without pow
  vec3 F = F0 + (1.0 - F0) * f;
  vec3 spec = min(D * F / (4.0 * max(vh * vh, 0.05)), vec3(4.0));
  vec3 diffuse = base * (1.0 - kMetallic);
  return (diffuse + spec) * lightColor * (nl * atten);
}

vec3 shadeFinish(vec3 base, vec3 lit, vec3 normal, vec3 view, float time) {
  float ndv = max(dot(normal, view), 0.0);
  vec3 R = reflect(-view, normal);
  vec3 env = kbEnv(R, kRoughness);                          // the environment picture blurred by roughness, or the sky / ground gradient
  vec3 F0 = mix(vec3(0.04), base, kMetallic);
  float f = 1.0 - ndv;
  f = f * f * f * f * f;
  vec3 F = F0 + (max(vec3(1.0 - kRoughness), F0) - F0) * f;
  return lit + env * F * (1.0 - 0.8 * kRoughness);
}
