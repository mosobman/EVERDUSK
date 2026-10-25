import "../../camera";

[[vk::binding(0,2)]]
Sampler2D<float4> InputColor : register(t0, space2);
[[vk::binding(1,2)]]
Sampler2D<float> InputDepth : register(t1, space2);
[[vk::binding(2,2)]]
StructuredBuffer<CameraData> CameraBuffer : register(t2, space2);
[[vk::binding(3,2)]]
StructuredBuffer<PlanetData> PlanetBuffer : register(t3, space2);

struct FSInput { float4 position : SV_Position; float2 uv : TEXCOORD0; };
struct FSOutput {
    float4 colour : SV_Target0;
    float depthValue : SV_Target1;
    float depth : SV_Depth;
};

float3 unproject(float2 uv, float depth, CameraData camera) {
    float4 clip = float4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, depth, 1.0);
    float4 world = mul(camera.InverseViewProjectionMatrix, clip);
    return world.xyz / world.w;
}

float3 view_ray(float2 uv, CameraData camera) {
    // Reconstruct from the exact inverse view-projection used to render the mesh.
    // Reverse-Z depth 1 is the near plane, so this remains finite with an
    // infinite far plane and cannot drift from the renderer's camera basis.
    float2 ndc = float2(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0);
    float4 near_clip = float4(ndc, 1.0, 1.0);
    float4 near_world = mul(camera.InverseViewProjectionMatrix, near_clip);
    float3 near_position = near_world.xyz / near_world.w;
    return normalize(near_position - camera.CameraPosition.xyz);
}

bool sphere_interval(float3 origin, float3 direction, float3 center, float radius, out float nearHit, out float farHit) {
    float3 offset = origin - center;
    float b = dot(offset, direction);
    float c = dot(offset, offset) - radius * radius;
    float discriminant = b * b - c;
    if (discriminant < 0.0) { nearHit = 0.0; farHit = 0.0; return false; }
    float root = sqrt(discriminant);
    nearHit = -b - root;
    farHit = -b + root;
    return farHit > 0.0;
}

[shader("fragment")]
FSOutput main(FSInput input) {
    CameraData camera = CameraBuffer[0];
    float4 scene = InputColor.Sample(input.uv);
    float depth = InputDepth.SampleLevel(input.uv, 0.0);
    float3 ray = view_ray(input.uv, camera);
    float3 fog = float3(0.0, 0.0, 0.0);
    float transmittance = 1.0;

    for (uint i = 0; i < camera.PlanetCount; ++i) {
        PlanetData planet = PlanetBuffer[i];
        float nearHit, farHit;
        float atmosphereRadius = planet.positionRadius.w + 180.0;
        if (!sphere_interval(camera.CameraPosition.xyz, ray, planet.positionRadius.xyz, atmosphereRadius, nearHit, farHit)) continue;
        float segmentStart = max(nearHit, 0.0);
        // Reverse-Z depth 0 is the infinite-distance/background limit.
        // Use the atmosphere boundary for that ray instead of unprojecting w=0.
        float segmentEnd = farHit;
        if (depth > 1e-7) {
            float3 scenePoint = unproject(input.uv, depth, camera);
            segmentEnd = min(farHit, distance(camera.CameraPosition.xyz, scenePoint));
        }
        float segmentLength = max(segmentEnd - segmentStart, 0.0);
        if (segmentLength <= 0.0) continue;

        float3 midpoint = camera.CameraPosition.xyz + ray * (segmentStart + segmentLength * 0.5);
        float altitude = max(length(midpoint - planet.positionRadius.xyz) - planet.positionRadius.w, 0.0);
        float density = exp(-altitude / 60.0);
        float3 sunDirection = normalize(camera.LightPosition.xyz - midpoint);
        float sunPhase = 0.35 + 0.65 * pow(max(dot(ray, sunDirection), 0.0), 8.0);
        float amount = 1.0 - exp(-segmentLength * density * 0.001);
        fog += transmittance * float3(0.2, 0.48, 0.9) * sunPhase * amount;
        transmittance *= 1.0 - amount;
    }

    float3 sunDirection = normalize(camera.LightPosition.xyz - camera.CameraPosition.xyz);
    float sunAngle = acos(clamp(dot(ray, sunDirection), -1.0, 1.0));
    bool sunOccluded = false;
    for (uint i = 0; i < camera.PlanetCount; ++i) {
        float sunNear, sunFar;
        if (sphere_interval(
            camera.CameraPosition.xyz,
            sunDirection,
            PlanetBuffer[i].positionRadius.xyz,
            PlanetBuffer[i].positionRadius.w,
            sunNear,
            sunFar
        )) {
            sunOccluded = true;
            break;
        }
    }
    float disk = sunOccluded ? 0.0 : 1.0 - smoothstep(0.012, 0.018, sunAngle);
    float halo = exp(-sunAngle * 28.0) * 0.35;
    float3 sunColour = camera.LightColour.rgb * (disk * 20.0 + halo);
    float3 finalColour = scene.rgb * transmittance + fog + sunColour;
    FSOutput output;
    output.colour = float4(finalColour, 1.0);
    output.depthValue = depth;
    output.depth = depth;
    return output;
}
