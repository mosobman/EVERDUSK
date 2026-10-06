struct VSOutput {
    float4 position : SV_Position;
    float4 colour   : TEXCOORD0;
};

[shader("vertex")]
VSOutput main(uint vertex_id : SV_VertexID) {
	float4 positions[6] = {
		float4(-0.8, +0.8, 0.0, 1.0), // 0
        float4(-0.8, -0.8, 0.0, 1.0), // 1
        float4(+0.8, -0.8, 0.0, 1.0), // 2
        float4(-0.8, +0.8, 0.0, 1.0), // 0
        float4(+0.8, -0.8, 0.0, 1.0), // 2
        float4(+0.8, +0.8, 0.0, 1.0), // 3
    };
    float4 colours[6] = {
	    float4(1.0, 0.0, 0.0, 1.0), // 0
	    float4(0.0, 1.0, 0.0, 1.0), // 1
	    float4(0.0, 0.0, 1.0, 1.0), // 2
	    float4(1.0, 0.0, 0.0, 1.0), // 0
	    float4(0.0, 0.0, 1.0, 1.0), // 2
	    float4(1.0, 1.0, 1.0, 0.0), // 3
    };
    
    VSOutput output;
    output.position = positions[vertex_id];
    output.colour = colours[vertex_id];
    return output;
}
