import "../../camera";
import "triangle";

[[vk::binding(0,2)]]
StructuredBuffer<CameraData> CameraBuffer : register(t0, space2);

[[vk::binding(0,3)]]
cbuffer uniforms : register(b0, space3) {
	uint flatshading;
} uniforms;


// 3D Hash function to generate pseudorandom values at lattice points
float hash3D(int3 p)
{
    float3 s = float3(p);
    return frac(sin(dot(s, float3(127.1, 311.7, 74.7))) * 43758.5453123);
}

// Computes 3D Value Noise and its spatial derivatives analytically
// Returns: float4( value, dnoise/dx, dnoise/dy, dnoise/dz )
float4 value_noise_3d_dh(float3 p)
{
    int3 i = int3(floor(p));
    float3 f = frac(p);

    // Quintic interpolation curve (Hermite): u = 6f^5 - 15f^4 + 10f^3
    // Derivative of u: du = 30f^4 - 60f^3 + 30f^2
    float3 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    float3 du = 30.0 * f * f * (f * (f - 2.0) + 1.0);

    // Look up values at the 8 corners of the 3D lattice cell
    float a = hash3D(i + int3(0, 0, 0));
    float b = hash3D(i + int3(1, 0, 0));
    float c = hash3D(i + int3(0, 1, 0));
    float d = hash3D(i + int3(1, 1, 0));
    float e = hash3D(i + int3(0, 0, 1));
    float hd = hash3D(i + int3(1, 0, 1)); // 'h' is used below to avoid conflict
    float g = hash3D(i + int3(0, 1, 1));
    float h = hash3D(i + int3(1, 1, 1));

    // Structural factors for trilinear interpolation math
    float k0 =   a;
    float k1 =   b - a;
    float k2 =   c - a;
    float k3 =   e - a;
    float k4 =   a - b - c + d;
    float k5 =   a - b - e + hd;
    float k6 =   a - c - e + g;
    float k7 = - a + b + c - d + e - hd - g + h;

    // Calculate final interpolated noise value
    float noise_val = k0 + k1*u.x + k2*u.y + k3*u.z + k4*u.x*u.y + k5*u.x*u.z + k6*u.y*u.z + k7*u.x*u.y*u.z;

    // Calculate 3D analytical derivatives via chain rule
    float3 derivative;
    derivative.x = du.x * (k1 + k4*u.y + k5*u.z + k7*u.y*u.z);
    derivative.y = du.y * (k2 + k4*u.x + k6*u.z + k7*u.x*u.z);
    derivative.z = du.z * (k3 + k5*u.x + k6*u.y + k7*u.x*u.y);

    return float4(noise_val, derivative);
}

// Computes 3D fBM with accumulating analytical derivatives
// Returns: float4( total_noise, total_dx, total_dy, total_dz )
float4 fbm_3d_dh(float3 p, int octaves, float lacunarity, float gain)
{
    float total_noise = 0.0;
    float3 total_deriv = float3(0.0, 0.0, 0.0);
    
    float amplitude = 0.5;
    float frequency = 1.0;

    for (int i = 0; i < octaves; i++)
    {
        // Sample 3D noise and its derivatives
        float4 n = value_noise_3d_dh(p * frequency);
        
        total_noise += amplitude * n.x;           // Accumulate volume values
        total_deriv += amplitude * n.yzw * frequency; // Accumulate gradients scaled by frequency
        
        amplitude *= gain;
        frequency *= lacunarity;
    }

    return float4(total_noise, total_deriv);
}

// Normal for displacing an existing arbitrary 3D surface
float3 calculate_displaced_surface_normal(
    float3 world_pos,
    float3 vertex_normal,
    float3 camera_position,
    int octaves,
    float bump_strength)
{
    // The normal noise is sub-world-unit detail and aliases at distance. Fade
    // the entire perturbation out before it becomes visually unstable.
    float camera_distance = distance(camera_position, world_pos);
    float detail_fade = 1.0 - smoothstep(64.0, 1024.0, camera_distance);
    if (detail_fade <= 0.0)
        return normalize(vertex_normal);

    float4 fbm_data = fbm_3d_dh(world_pos, octaves, 2.0, 0.5);
    float3 gradient = fbm_data.yzw;

    // Project the 3D gradient vector onto the tangent plane of the mesh
    // This removes the component of the noise pointing out of the surface
    float3 surface_gradient = gradient - dot(gradient, vertex_normal) * vertex_normal;

    // Offset the original vertex normal using the surface gradient
    float3 bumped_normal = normalize(vertex_normal - (bump_strength * detail_fade) * surface_gradient);
    
    return bumped_normal;
}


struct FSOutput {
    float4 colour : SV_Target0;
    float depthValue : SV_Target1;
};

[shader("fragment")]
FSOutput main(FSInput input) {
	CameraData camera = CameraBuffer[0];
	float3 N = normalize(input.normal);
	if (uniforms.flatshading != 0) {
		N = normalize(-cross(ddx(input.worldPos), ddy(input.worldPos)));
		if (dot(N, input.normal) < 0.0) N = -N;
	}
	N = calculate_displaced_surface_normal(input.worldPos, N, camera.CameraPosition.xyz, 8, 0.5);
	float3 V = normalize(camera.CameraPosition.xyz - input.worldPos);
	float3 L = normalize(camera.LightPosition.xyz - input.worldPos);
	float3 H = normalize(V + L);

	float roughness = 0.72;
	float metallic = 0.0;
	float alpha = roughness * roughness;
	float alpha2 = alpha * alpha;
	float nDotL = max(dot(N, L), 0.0);
	float nDotV = max(dot(N, V), 0.001);
	float nDotH = max(dot(N, H), 0.0);
	float vDotH = max(dot(V, H), 0.0);

	float denominator = nDotH * nDotH * (alpha2 - 1.0) + 1.0;
	float distribution = alpha2 / max(3.14159265 * denominator * denominator, 0.0001);
	float k = (roughness + 1.0) * (roughness + 1.0) / 8.0;
	float geometryV = nDotV / (nDotV * (1.0 - k) + k);
	float geometryL = nDotL / (nDotL * (1.0 - k) + k);
	float3 f0 = lerp(float3(0.04, 0.04, 0.04), input.colour.rgb, metallic);
	float3 fresnel = f0 + (1.0 - f0) * pow(1.0 - vDotH, 5.0);
	float3 specular = distribution * geometryV * geometryL * fresnel / max(4.0 * nDotV * nDotL, 0.001);
	float3 diffuse = (1.0 - fresnel) * (1.0 - metallic) * input.colour.rgb / 3.14159265;

	float3 direct = (diffuse + specular) * camera.LightColour.rgb * nDotL * 4.0;
	float3 ambient = input.colour.rgb * (0.08 + 0.12 * max(N.y, 0.0));
	float3 finalColour = ambient + direct;
    FSOutput output;
    output.colour = float4(finalColour, 1.0);
    output.depthValue = input.position.z;
    return output;
}
