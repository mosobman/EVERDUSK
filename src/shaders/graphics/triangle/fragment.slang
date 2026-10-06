struct PSInput {
    float4 position : SV_Position;
    float4 colour   : TEXCOORD0;
};

[shader("fragment")]
float4 main(PSInput input) : SV_Target0 {
    return input.colour;
}
