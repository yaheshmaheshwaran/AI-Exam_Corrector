water has to be pumped or pumped out to the control tank.
4. Then after making decision the processor will tell it to actuator and it will do the physical action.

The main mechanism used here is if-else conditional statements.

<mermaid>
graph TD
    subgraph Water Management System
        A[Water-level sensor<br>Sensor data<br>(Overflow/Not)] --> B[Processor]
        B -- "Yes" --> C[Pump the water to outer tank]
        C --> D[Repeat]
        B -- "No" --> E{No water?}
        E -- "Yes" --> F[Pump more water]
        F --> G[Repeat]
        E -- "No" --> H[Nothing changed]
    end

    style A fill:#fff,stroke:#333,stroke-width:2px,color:#333
    style B fill:#fff,stroke:#333,stroke-width:2px,color:#333
    style C fill:#fff,stroke:#333,stroke-width:2px,color:#333
    style D fill:#fff,stroke:#333,stroke-width:2px,color:#333
    style E fill:#fff,stroke:#333,stroke-width:2px,color:#333
    style F fill:#fff,stroke:#333,stroke-width:2px,color:#333
    style G fill:#fff,stroke:#333,stroke-width:2px,color:#333
    style H fill:#fff,stroke:#333,stroke-width:2px,color:#333
</mermaid>

<watermark>Beyond</watermark>

Page No. 10