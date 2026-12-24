#version 460
#extension GL_EXT_ray_tracing : require
// The number of the instance and the distance, in one number.
layout(location = 0) rayPayloadInEXT uint answer;
void main() { answer = gl_InstanceCustomIndexEXT * 10 + uint(round(gl_HitTEXT)); }
