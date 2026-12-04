water has to be pumped or pumped out to the control tank.
4. Then after making decision the processor will tell it to actuator and it will do the physical action.

The main mechanism used here is if-else conditional statements.

<mermaid>
graph TD
    subgraph WORKFLOW:
        A[Water-level sensor<br>Sensor data<br>(Overflow/Not)]
        B[Processor]
        C{overflow?}
        D[Pump the water to outer tank]
        E[Repeat]
        F{No water?}
        G[Pump more water]
        H[Nothing changed]

        A --> B
        B --> C
        C -- Yes --> D
        D --> E
        E --> B
        C -- No --> F
        F -- Yes --> G
        G --> H
        H --> B
        F -- No --> H
    end
</mermaid>

Page No. 10