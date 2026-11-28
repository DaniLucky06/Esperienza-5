V_cc = 10;
R_c = 220;
i_sat = V_cc / R_c;

[i_b , i_c, V_b, R_nom, ris_i_b, ris_i_c] = readvars("dati1.csv");
% elaborazione dati
    mask = i_b < 0.000095;
    i_b_masked = i_b(mask);
    i_c_masked = i_c(mask);
    
    N_div = 50; % divisioni scala
    read_div = .5; % mezzo step di res.
    class_pct = 0.01; % classe strumento
    
    % Reading uncertainty
    W_read_b = (ris_i_b ./ N_div) .* read_div;
    W_read_c = (ris_i_c ./ N_div) .* read_div;
    
    % Class uncertainty (W_class = 2 * class_pct * FS)
    W_class_b = 2 .* class_pct .* ris_i_b;
    W_class_c = 2 .* class_pct .* ris_i_c;
    
    % Total standard uncertainty
    err_i_b = sqrt((W_read_b ./ sqrt(12)).^2 + (W_class_b ./ sqrt(12)).^2);
    err_i_c = sqrt((W_read_c ./ sqrt(12)).^2 + (W_class_c ./ sqrt(12)).^2);
    
    err_i_b_masked = err_i_b(mask);
    err_i_c_masked = err_i_c(mask);

F = [ones(length(i_b_masked),1) i_b_masked];

[fitout] = regressione_retta(i_b_masked, i_c_masked, err_i_c_masked, 'dx', err_i_b_masked);

    plot(i_b, (fitout.b + fitout.m .* i_b)); hold on;
    set(gca, 'XScale','log', 'YScale','log');
    errorbar(i_b,i_c, err_i_c, err_i_c, err_i_b, err_i_b,'.');
    yline(i_sat, '--');

figure;
    plot(i_b_masked,(fitout.b + fitout.m .* i_b_masked)); hold on;
    errorbar(i_b_masked,i_c_masked, err_i_c_masked, err_i_c_masked, err_i_b_masked, err_i_b_masked,'.');

beta = fitout.m;
dBeta = fitout.b;

%% interruttore
R_b = 1e4;
V_quadra = 5;

% accensione
    [t, V1, V2] = get_rigol_csv('Interruttore\accensione');
    plot(t, V1); hold on;
    plot(t, V2);
    yline(V_cc, 'k--', 'Label', 'V_{cc}');
    yline(V_quadra, 'k--', 'Label', 'V_{quadra}');
    yline(0, 'k--');

figure;
% spegnimento
    [t, V1, V2] = get_rigol_csv('Interruttore\spegnimento');
    plot(t, V1); hold on;
    plot(t, V2);
    yline(V_cc, 'k--', 'Label', 'V_{cc}');
    yline(V_quadra, 'k--', 'Label', 'V_{quadra}');
    yline(0, 'k--');

%% emitter follower in continua
R_e = 464.5;
FS = 50e-6; % fondo scala ICE
N_div = 50; % divisioni scala
read_div = .5; % mezzo step di res.
class_pct = 0.01; % classe strumento

[V_b, V_e, i_b] = readvars("emitter_follower_continua.csv");

% errori corrente
    % Reading uncertainty
    W_read_b = (FS ./ N_div) .* read_div;
    
    % Class uncertainty
    W_class_b = 2 .* class_pct .* FS;
    
    % Total standard uncertainty
    err_i_b = sqrt((W_read_b ./ sqrt(12)).^2 + (W_class_b ./ sqrt(12)).^2);

V_be = V_b - V_e;
i_e = V_e ./ R_e;
i_c = i_b + i_e;

betas = i_c ./ i_b;
beta = mean(betas);
dBeta = std(betas) / sqrt(length(betas));

[fitFollower] = regressione_retta(i_b, V_b);
figure; hold on;
plot(i_b, V_b, 'x');
plot(i_b, fitFollower.b + fitFollower.m .* i_b, 'r');

Z_in_fit = fitFollower.m;
Z_in_modello = beta * R_e;

% i_c in funzione di V_be, eventualmente con una stima (fit) di r_e
figure;
    plot(V_be, i_c, 'x'); % una MERDA, non abbiamo acquisito V_be direttamente e la risoluzione che abbiamo su V_b e V_e fa cagare...

%% emitter follower in alternata
f_0 = 1000;
V_pp_clipping = 16;
f_trasferimento = [20, 500, 1000, 7000, 16000, 30000, 70000, 100, 300, 700, 50];

[t, V1, V2] = get_rigol_csv('amplificatore\base');
plot(t, V1); hold on;
plot(t, V2);
