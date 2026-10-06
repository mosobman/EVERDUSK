struct VSInput {
    float3 position : TEXCOORD0;
    float4 colour   : TEXCOORD1;
};

struct VSOutput {
    float4 position : SV_Position;
    float4 colour   : TEXCOORD0;
};

[shader("vertex")]
VSOutput main(VSInput input) {
    VSOutput output;
    output.position = float4(input.position, 1.0);
    output.colour = input.colour;
    return output;
}
