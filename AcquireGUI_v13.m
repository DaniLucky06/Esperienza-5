function h = AcquireGUI_v13(Verb)
%ACQUIREGUI_V13 Scarica la memoria dell'oscilloscopio Rigol MSO2000A/DS2000A.
%
%   AcquireGUI_v13
%   AcquireGUI_v13('simulate',true)     % prova senza strumento collegato
%
% Acquisisce i canali accesi sull'oscilloscopio con le impostazioni che
% trova sullo strumento, e di ogni Scan produce:
%   - una matrice nel workspace base: [tempo, CH1] o [tempo, CH1, CH2]
%   - un CSV leggibile da get_rigol_csv
%   - un .txt con i parametri dello strumento e le misure scelte
%
% FILE NECESSARI accanto a questo:
%   MATLAB/+OscRig/RigolMSO2010A.m      obbligatorio
%   MATLAB/+OscRig/FakeRigol.m          solo per 'simulate',true
% La cartella +OscRig e' un package: il "+" va conservato e sul path va
% messa la cartella MATLAB che la contiene (ci pensa l'addpath qui sotto).
%
% Si lancia dalla sua cartella; aggiunge da sola al path quello che le
% serve, quindi la cartella puo' stare dove vuoi.
%
% COSA DECIDI SULLO STRUMENTO, non qui: quali canali accendere e il tipo
% di campionamento (:ACQuire:TYPE). La GUI li legge e si adatta.

arguments
    Verb.simulate (1,1) logical = false
end

% Percorsi: tutto viene cercato rispetto alla posizione di QUESTO file, non
% alla cartella corrente, quindi la cartella puo' stare dove si vuole.
here = fileparts(mfilename('fullpath'));

% +OscRig e' un package: sul path va la cartella che lo CONTIENE. Si
% accettano i due modi in cui la copia viene fatta di solito.
found = '';
for candidate = {fullfile(here,'MATLAB'), here, fullfile(here,'..','MATLAB')}
    if isfolder(fullfile(candidate{1},'+OscRig'))
        found = candidate{1};
        break
    end
end
if isempty(found)
    error('AcquireGUI:missingPackage', ...
        ['Non trovo la cartella "+OscRig". Copiala in:\n  %s\n', ...
         'accanto a %s.m, conservando il "+" nel nome.'], ...
        fullfile(here,'MATLAB'), mfilename);
end
addpath(here,found);
if exist('OscRig.RigolMSO2010A','class') ~= 8
    error('AcquireGUI:missingClass', ...
        'Trovata "%s\\+OscRig" ma manca RigolMSO2010A.m.',found);
end

simulate = Verb.simulate;


Osc = [];                       % strumento, vuoto finche' non si fa Init
lastData = [];                  % ultima acquisizione
sweepToRestore = '';            % modo di sweep da rimettere dopo :SINGle
trigReport     = '';            % com'e' andato il trigger nell'ultimo Scan

FORMAT = 'BYTE';                % :WAV:DATA? trasferisce 8 bit comunque

% Accumulo della media: il tempo e' FISSATO, non si interroga lo strumento.
% Ogni acquisizione dura MemDepth/SampleRate (il manuale usa questo rapporto
% come tempo a 2-275), ma fra una acquisizione e la successiva lo strumento
% si ri-arma: la prova DiagnosiAttesa ha misurato che sotto mezzo secondo la
% seconda acquisizione non e' pronta. Quindi si contano nAvg acquisizioni
% lunghe almeno SCATTO_MINIMO.
SCATTO_MINIMO  = 0.5;           % s, tempo minimo per una acquisizione
ATTESA_MASSIMA = 180;           % s, limite di sicurezza dell'accumulo

% Colori come sull'oscilloscopio: CH1 giallo, CH2 blu. Il giallo e' un oro
% scuro perche' il giallo pieno su fondo bianco non si legge. Il colore
% segue il CANALE, non la colonna: leggendo solo CH2 la curva resta blu.
CHCOLOR = [0.93 0.69 0.13      % CH1
           0.00 0.45 0.74];    % CH2

% Profondita' di memoria: coppie [un canale acceso, due canali accesi].
% I valori ammessi da :ACQ:MDEPth dipendono da quanti canali sono accesi
% (manuale 2-12): con uno la memoria e' interleave e raddoppia, con due e'
% condivisa. Un valore dell'insieme sbagliato viene ignorato in silenzio.
% 'screen' non usa la memoria: sono i 1400 punti di :WAV:MODE NORM.
DEPTH_ITEMS = {'1400 (schermo)','14000 / 7000','140000 / 70000', ...
               '1400000 / 700000','14000000 / 7000000','AUTO'};
DEPTH_PAIRS = {'screen',[14000 7000],[140000 70000], ...
               [1400000 700000],[14000000 7000000],'auto'};

% Misure: il catalogo sta nella classe, qui si nascondono le voci che non
% servono. Le voci 'pair' (fase, ritardo) si leggono solo con due canali.
MEAS_CAT  = OscRig.RigolMSO2010A.MEASITEMS;
MEAS_CAT  = MEAS_CAT(~ismember(MEAS_CAT(:,1),{'OVER','PRES','PER'}),:);
MEAS_CODES  = MEAS_CAT(:,1)';
MEAS_LABELS = MEAS_CAT(:,2)';
for ii = 1:numel(MEAS_LABELS)
    if strcmp(MEAS_CAT{ii,4},'pair')
        MEAS_LABELS{ii} = [MEAS_LABELS{ii},'  (CH1-CH2)'];
    end
end
MEAS_DEFAULT = {'VPP','VAMP','VRMS','VMAX','VMIN','FREQ','RPH','FPH'};

%% ------------------------------------------------------------- finestra
name = 'Acquisizione oscilloscopio Rigol';
if simulate
    name = [name,'  [SIMULAZIONE - nessuno strumento collegato]'];
end
fig = uifigure('Name',name,'Position',[100 100 1060 910]);
outer = uigridlayout(fig,[1 2]);
outer.ColumnWidth = {300,'1x'};
outer.RowHeight = {'1x'};

panel = uipanel(outer,'Title','Strumento');
g = uigridlayout(panel,[22 2]);
g.Scrollable = 'on';            % su schermi piccoli il pannello scorre
g.ColumnWidth = {110,'1x'};
g.RowHeight = {26,26,30,34,26,34,24,26,26,26,24,24,20,120,26,24,24,26,26,24,36,'1x'};
g.RowSpacing = 6;

uilabel(g,'Text','Indirizzo IP');
addrField = uieditfield(g,'text','Value','10.160.101.164');

uilabel(g,'Text','Porta');
portField = uieditfield(g,'numeric','Value',5555,'Limits',[1 65535], ...
    'RoundFractionalValues','on');

initBtn = uibutton(g,'Text','Init','ButtonPushedFcn',@(~,~) doInit());
initBtn.Layout.Column = [1 2];

idnLabel = uilabel(g,'Text','non connesso','FontColor',[0.45 0.45 0.45], ...
    'WordWrap','on');
idnLabel.Layout.Column = [1 2];

uilabel(g,'Text','Profondita'' [pts]');
depthDrop = uidropdown(g,'Items',DEPTH_ITEMS,'ItemsData',DEPTH_PAIRS, ...
    'Value',DEPTH_PAIRS{2},'Enable','off', ...
    'ValueChangedFcn',@(~,~) refreshState());

stateLabel = uilabel(g,'Text','','FontSize',11, ...
    'FontColor',[0.35 0.35 0.35],'WordWrap','on');
stateLabel.Layout.Column = [1 2];

runCheck = uicheckbox(g,'Text','Rimetti in RUN dopo lo Scan', ...
    'Value',true,'Enable','off');
runCheck.Layout.Column = [1 2];

uilabel(g,'Text','Cartella');
folderField = uieditfield(g,'text','Value',pwd,'Enable','off');

browseBtn = uibutton(g,'Text','Sfoglia...','Enable','off', ...
    'ButtonPushedFcn',@(~,~) browseFolder());
browseBtn.Layout.Column = [1 2];

uilabel(g,'Text','File');
fileField = uieditfield(g,'text','Value','acquisizione.csv','Enable','off');

saveCheck = uicheckbox(g,'Text','Salva il CSV','Value',true,'Enable','off');
saveCheck.Layout.Column = [1 2];

infoCheck = uicheckbox(g,'Text','Salva i parametri (.txt)','Value',true, ...
    'Enable','off','ValueChangedFcn',@(~,~) refreshMeasCheck());
infoCheck.Layout.Column = [1 2];

measLabel = uilabel(g,'Text','...con queste misure:','FontSize',11);
measLabel.Layout.Column = [1 2];

measList = uilistbox(g,'Items',MEAS_LABELS,'ItemsData',MEAS_CODES, ...
    'Multiselect','on','Value',MEAS_DEFAULT,'Enable','off', ...
    'ValueChangedFcn',@(~,~) refreshMeasHint());
measList.Layout.Column = [1 2];

allBtn = uibutton(g,'Text','Tutte','Enable','off', ...
    'ButtonPushedFcn',@(~,~) set(measList,'Value',MEAS_CODES));
noneBtn = uibutton(g,'Text','Nessuna','Enable','off', ...
    'ButtonPushedFcn',@(~,~) set(measList,'Value',{}));

cleanCheck = uicheckbox(g,'Text','Lascia a monitor solo queste', ...
    'Value',true,'Enable','off');
cleanCheck.Layout.Column = [1 2];

numCheck = uicheckbox(g,'Text','Salvataggi ripetuti numerati (_1, _2, ...)', ...
    'Value',false,'Enable','off','ValueChangedFcn',@(~,~) refreshNumField());
numCheck.Layout.Column = [1 2];

uilabel(g,'Text','Prossimo n.');
numField = uieditfield(g,'numeric','Value',1,'Limits',[1 Inf], ...
    'RoundFractionalValues','on','Enable','off');

uilabel(g,'Text','Variabile');
varField = uieditfield(g,'text','Value','data','Enable','off');

wsCheck = uicheckbox(g,'Text','Carica nel workspace','Value',true,'Enable','off');
wsCheck.Layout.Column = [1 2];

scanBtn = uibutton(g,'Text','Scan','Enable','off', ...
    'ButtonPushedFcn',@(~,~) doScan());
scanBtn.Layout.Column = [1 2];

statusLabel = uilabel(g,'Text','','WordWrap','on','VerticalAlignment','top');
statusLabel.Layout.Column = [1 2];

ax = uiaxes(outer);
xlabel(ax,'Tempo [s]');
ylabel(ax,'Tensione [V]');
grid(ax,'on');
title(ax,'nessuna acquisizione');

fig.CloseRequestFcn = @(~,~) onClose();

if nargout > 0
    h = struct('fig',fig,'addrField',addrField,'portField',portField, ...
        'simulate',simulate,'initBtn',initBtn,'idnLabel',idnLabel, ...
        'depthDrop',depthDrop,'stateLabel',stateLabel,'runCheck',runCheck, ...
        'folderField',folderField,'browseBtn',browseBtn, ...
        'fileField',fileField,'saveCheck',saveCheck, ...
        'infoCheck',infoCheck,'measList',measList, ...
        'allBtn',allBtn,'noneBtn',noneBtn,'measCodes',{MEAS_CODES}, ...
        'cleanCheck',cleanCheck,'measLabel',measLabel, ...
        'refreshMeasHint',@refreshMeasHint, ...
        'numCheck',numCheck,'numField',numField, ...
        'varField',varField,'wsCheck',wsCheck,'scanBtn',scanBtn, ...
        'statusLabel',statusLabel,'ax',ax, ...
        'doInit',@doInit,'doScan',@doScan,'refreshState',@refreshState, ...
        'getOsc',@currentOsc,'getData',@currentData);
end

%% ------------------------------------------------------------- callback

    function o = currentOsc()
        % nested, non anonima: una handle anonima congelerebbe l'Osc vuoto
        o = Osc;
    end

    function d = currentData()
        d = lastData;
    end

% ---------------------------------------------------------------------
    function doInit()
        closeInstrument();
        setControls('off');
        initBtn.Enable = 'off';
        status('connessione in corso...',[0 0 0]);
        drawnow;

        try
            if simulate
                Osc = OscRig.RigolMSO2010A(OscRig.FakeRigol);
            else
                Osc = OscRig.RigolMSO2010A(addrField.Value,portField.Value);
            end
            idn = strtrim(char(Osc.get_idn()));
            if isempty(idn)
                error('AcquireGUI:noIdn','*IDN? non ha risposto.');
            end
            idnLabel.Text = idn;
            idnLabel.FontColor = [0 0.45 0];
            setControls('on');
            refreshState();
            status('pronto',[0 0.45 0]);
        catch err
            closeInstrument();
            idnLabel.Text = 'non connesso';
            idnLabel.FontColor = [0.45 0.45 0.45];
            status(sprintf('connessione fallita\n%s',err.message),[0.7 0 0]);
            alert(err.message,'Init fallito');
        end
        initBtn.Enable = 'on';
    end

% ---------------------------------------------------------------------
    function pulisciMisure()
        % :MEASure:CLEar ALL cancella le misure a monitor. Va dato lontano
        % dai trasferimenti: dopo una lettura dello schermo lo strumento si
        % piantava e serviva il riavvio.
        if ~infoCheck.Value || ~cleanCheck.Value
            return
        end
        if isempty(cellstr(measList.Value))
            return
        end
        try
            Osc.clear_measurements('item','ALL');
        catch
        end
    end

% ---------------------------------------------------------------------
    function doScan()
        if isempty(Osc)
            alert('Fai prima Init.','Nessuno strumento');
            return
        end

        setControls('off');
        initBtn.Enable = 'off';
        dlg = [];
        if strcmp(fig.Visible,'on')
            dlg = uiprogressdlg(fig,'Title','Acquisizione', ...
                'Message','scarico i dati...','Indeterminate','on');
        end
        cleanup = onCleanup(@() closeDialog(dlg));

        try
            chans = displayedChannels();

            % Prima di acquisire: se si vogliono a monitor solo le misure
            % scelte, il display si svuota ORA, quando non c'e' nessun
            % trasferimento in corso. L'effetto a schermo e' lo stesso,
            % perche' le misure scelte vengono riattivate dalle
            % interrogazioni che scrivono il .txt (manuale 2-210:
            % interrogare una misura la attiva).
            pulisciMisure();

            % i nomi si risolvono prima di acquisire, cosi' una cartella
            % sbagliata si scopre subito e non dopo il trasferimento
            suffix = '';
            csvFull = '';
            infoFull = '';
            idx = [];
            if numCheck.Value
                idx = max(1,round(numField.Value));
                if saveCheck.Value || infoCheck.Value
                    [csvFull,infoFull,idx] = nextFreePair( ...
                        fileField.Value,folderField.Value,idx);
                end
                suffix = sprintf('_%d',idx);
            elseif saveCheck.Value || infoCheck.Value
                csvFull  = csvPath(fileField.Value,folderField.Value,'');
                infoFull = infoPath(csvFull);
            end

            depthNote = applyDepth(chans);

            % Un solo scatto singolo in ogni caso: si conclude da solo con
            % un record completo (manuale 2-3), senza attese stimate. La
            % media non va rifatta qui: in modo AVERages la fa lo strumento
            % accumulando sui trigger, ed e' per questo che fra due Scan la
            % GUI lo lascia in RUN.
            [acqType,nAvg] = acqInfo();
            captureNote = '';
            trigReport  = '';           % non deve restare quello di prima
            if isScreenMode()
                % lo schermo si legge in RUN, non serve nessuno scatto: la
                % traccia e' quella che lo strumento sta disegnando
                trigReport = sprintf(['trigger %s: letto dallo schermo in ', ...
                    'RUN, senza scatto'],sorgenteOra());
            elseif startsWith(acqType,'AVER')
                captureNote = captureAccumulated(nAvg);
            else
                captureNote = captureOne();
            end
            if ~isempty(captureNote)
                depthNote = strtrim(sprintf('%s\n%s',depthNote,captureNote));
            end

            t0 = tic;
            data = acquire(chans);
            elapsed = toc(t0);

            % senza questo controllo una lettura vuota farebbe sbagliare
            % l'indice piu' avanti, con un errore incomprensibile
            if size(data,1) < 2
                error('AcquireGUI:noData', ...
                    'Lo strumento ha restituito %d punti.\n%s', ...
                    size(data,1),triggerHint());
            end

            resumeRun();

            lastData = data;
            plotData(data,chans);

            msg = sprintf('%s: %d punti, dt = %.3g s, %.1f s', ...
                chanText(chans),size(data,1),data(2,1)-data(1,1),elapsed);
            if startsWith(acqType,'AVER')
                msg = sprintf('%s\nmedia su %d acquisizioni',msg,nAvg);
            elseif ~strcmp(acqType,'NORM')
                msg = sprintf('%s\ncampionamento %s',msg,acqType);
            end
            % sempre, non solo quando qualcosa va storto: serve sapere se i
            % dati sono agganciati al trigger o auto-scatenati
            if ~isempty(trigReport)
                msg = sprintf('%s\n%s',msg,trigReport);
            end

            if wsCheck.Value
                vname = toWorkspace(data,varField.Value,suffix);
                msg = sprintf('%s\nworkspace: %s (%dx%d)',msg,vname, ...
                    size(data,1),size(data,2));
            end
            if saveCheck.Value
                writeCsv(data,csvFull,chans);
                msg = sprintf('%s\nfile: %s',msg,csvFull);
            end
            if infoCheck.Value
                status(sprintf('%s\nlettura dei parametri...',msg),[0 0 0]);
                writeInfo(infoFull,csvFull,data,chans);
                msg = sprintf('%s\nparametri: %s',msg,infoFull);
            end
            if numCheck.Value
                numField.Value = idx + 1;
            end

            if isempty(depthNote)
                status(msg,[0 0.45 0]);
            else
                status(sprintf('%s\n%s',msg,depthNote),[0.75 0.45 0]);
            end

        catch err
            resumeRun();
            status(sprintf('acquisizione fallita\n%s',err.message),[0.7 0 0]);
            alert(err.message,'Scan fallito');
        end

        setControls('on');
        refreshState();
        refreshMeasHint();
        initBtn.Enable = 'on';
    end

%% ----------------------------------------------- stato dello strumento

    function chans = displayedChannels()
        % si acquisisce quello che e' acceso sull'oscilloscopio
        chans = [];
        for c = [1 2]
            if Osc.get_ChannelDisplay('channel',c) > 0
                chans(end+1) = c; %#ok<AGROW>
            end
        end
        if isempty(chans)
            error('AcquireGUI:noChannel', ...
                'Nessun canale acceso sull''oscilloscopio: accendine almeno uno.');
        end
    end

    function [type,nAvg] = acqInfo()
        % tipo di campionamento impostato sullo strumento
        type = 'NORM';
        nAvg = 1;
        try
            type = upper(Osc.get_AcqType());
            if startsWith(type,'AVER')
                nAvg = Osc.get_Averages();
            end
        catch
        end
    end

    function tf = isScreenMode()
        tf = isequal(depthDrop.Value,'screen');
    end

    function tf = isAutoDepth()
        tf = isequal(depthDrop.Value,'auto');
    end

    function n = depthFor(chans)
        % un canale -> interleave, primo numero; due -> condivisa, secondo
        pair = depthDrop.Value;
        if isscalar(chans)
            n = pair(1);
        else
            n = pair(2);
        end
    end

% ---------------------------------------------------------------------
    function refreshState()
        % mostra cosa fara' il prossimo Scan, senza toccare lo strumento
        if isempty(Osc)
            return
        end
        try
            chans = displayedChannels();
        catch err
            stateLabel.Text = err.message;
            return
        end

        if isScreenMode()
            stateLabel.Text = sprintf(['%s dallo schermo: 1400 punti, niente ', ...
                'memoria interna, si legge anche in RUN'],chanText(chans));
            % Qui la media c'e' davvero nei dati, ed e' l'unica profondita'
            % in cui ci arriva: va detto, perche' e' quella da scegliere
            % quando si vogliono dati mediati.
            [tipoS,nAvgS] = acqInfo();
            if startsWith(tipoS,'AVER')
                stateLabel.Text = sprintf(['%s\nmedia su %d acquisizioni, ', ...
                    'fatta dallo strumento: qui arriva nei dati'], ...
                    stateLabel.Text,nAvgS);
            end
            return
        end

        srate = NaN;
        try
            srate = Osc.get_samplerate();
        catch
        end

        if isAutoDepth()
            stateLabel.Text = sprintf('%s, profondita'' AUTO%s', ...
                chanText(chans),srateText(srate));
        else
            stateLabel.Text = sprintf('%s, profondita'' %d punti%s', ...
                chanText(chans),depthFor(chans),srateText(srate));

            % Frequenza di campionamento = profondita' / (14 x base tempi).
            % Con la profondita' FISSA e la base tempi lunga la frequenza
            % richiesta esce dai limiti: lo strumento mostra "parameters
            % overranges", si blocca e la memoria resta vuota. Con AUTO la
            % profondita' la scegle lui e il problema non esiste.
            try
                ts = Osc.get_TimeScale();
                needed = depthFor(chans)/(14*ts);
                if ~isnan(srate) && srate > 0 && needed < 0.4*srate
                    stateLabel.Text = sprintf(['%s\nattenzione: con %g s/div ', ...
                        'questa profondita'' richiede %.3g Sa/s, fuori da quello ', ...
                        'che lo strumento sta usando (%.3g). Per tracce lunghe ', ...
                        'scegli AUTO.'],stateLabel.Text,ts,needed,srate);
                end
            catch
            end
        end

        % avviso preventivo: trigger su un canale spento
        try
            src = Osc.get_TrigSource();
            n = str2double(erase(upper(src),{'CHANNEL','CHAN'}));
            if ~isnan(n) && ~ismember(n,chans)
                stateLabel.Text = sprintf('%s\ntrigger su %s, che e'' spento', ...
                    stateLabel.Text,src);
            end
        catch
        end

        [type,nAvg] = acqInfo();
        switch true
            case startsWith(type,'AVER')
                % Misurato in laboratorio con ProvaMedie: la media arriva
                % nella traccia a schermo, non nel record profondo, che
                % torna identico con e senza medie. Quindi la profondita'
                % scelta decide se la media sara' nei dati o no, e va detto
                % prima dello Scan, non dopo.
                if isScreenMode()
                    stateLabel.Text = sprintf(['%s\nmedia su %d ', ...
                        'acquisizioni, fatta dallo strumento'], ...
                        stateLabel.Text,nAvg);
                else
                    stateLabel.Text = sprintf(['%s\nmedia su %d ', ...
                        'acquisizioni: NON arriva nei dati a questa ', ...
                        'profondita'', per averla scegli 1400 (schermo)'], ...
                        stateLabel.Text,nAvg);
                end
            case startsWith(type,'HRES')
                stateLabel.Text = sprintf(['%s\nalta risoluzione: migliora lo ', ...
                    'schermo, ma i dati scaricati restano a 8 bit'],stateLabel.Text);
            case startsWith(type,'PEAK')
                stateLabel.Text = sprintf('%s\nrilevamento di picco',stateLabel.Text);
        end
    end

%% ------------------------------------------------------- acquisizione

    function note = applyDepth(chans)
        % :ACQ:MDEPth viene accettato solo con lo strumento in RUN, e ogni
        % Scan lo lascia fermo: senza questo :RUN la profondita' non
        % cambierebbe dal secondo Scan in poi.
        note = '';
        if isScreenMode()
            return      % lo schermo non passa dalla memoria interna
        end

        if isAutoDepth()
            want = 'AUTO';
        else
            want = num2str(depthFor(chans));
        end

        Osc.check_errors('warn',false);     % svuota la coda prima
        Osc.set_run();
        pause(0.15);
        Osc.set_MemoryDepth('depth',want);

        % Cambiando profondita' lo strumento ri-arma: bisogna aspettare che
        % completi una acquisizione, altrimenti si ferma su una memoria
        % vuota e la lettura torna zero punti. Timeout generoso perche' con
        % trigger esterno l'impulso puo' arrivare dopo qualche secondo.
        note = '';

        % Lo strumento mette in coda cio' che rifiuta: e' qui che si legge
        % il "parameters overranges" che compare sul suo schermo.
        rejected = Osc.check_errors('warn',false);
        if ~isempty(rejected)
            note = strtrim(sprintf('%s\nlo strumento ha rifiutato: %s', ...
                note,strjoin(arrayfun(@(e) sprintf('%d %s',e.code,e.message), ...
                rejected,'UniformOutput',false),'; ')));
        end

        if strcmp(want,'AUTO')
            return
        end

        got = Osc.get_MemoryDepth();
        if ~isnan(got) && got ~= str2double(want)
            depthNote = sprintf(['attenzione: chiesti %s punti con %d canale/i ', ...
                'acceso/i, lo strumento usa %d.'],want,numel(chans),got);
            note = strtrim(sprintf('%s\n%s',note,depthNote));
        end
    end

% ---------------------------------------------------------------------
    function dur = recordDuration()
        % Durata del record: il manuale usa MemDepth/SampleRate come tempo
        % nella gamma di :TIMebase:MAIN:OFFSet (2-275).
        dur = NaN;
        try
            dur = Osc.get_MemoryDepth()/Osc.get_samplerate();
        catch
        end
        if isnan(dur) || dur <= 0
            dur = 0;
        end
    end

% ---------------------------------------------------------------------
    function note = captureOne()
        % Uno scatto singolo, e si aspetta che lo strumento si fermi DA
        % SOLO. Il manuale (:SINGle, 2-3) dice che in modo singolo "the
        % oscilloscope triggers once the trigger conditions are met and
        % then stops": quando si ferma, il record e' COMPLETO.
        %
        % E' l'unico modo di saperlo. :TRIG:STAT? = TD dice solo che il
        % trigger e' scattato, non che la memoria sia piena: fermandosi
        % lì si legge un record parziale, e sulle basi tempi lunghe
        % (record = MemDepth/SampleRate) la lettura torna zero punti.
        %
        % Il modo di sweep viene salvato e rimesso a posto da resumeRun,
        % cosi' l'impostazione dello strumento non cambia.
        note = '';
        dur = recordDuration();
        timeout = min(max(5,3*dur + 2),60);

        try
            sweepToRestore = Osc.get_TrigSweep();
        catch
            sweepToRestore = '';
        end

        Osc.query(':SINGle');
        t0 = tic;
        shown = false;
        while toc(t0) < timeout
            if strcmpi(Osc.get_TrigStatus(),'STOP')
                % Si e' fermato da solo, e in modo singolo lo strumento si
                % ferma soltanto quando le condizioni di trigger sono state
                % soddisfatte (2-3): quindi il record e' davvero agganciato
                % alla sorgente impostata, non auto-scatenato.
                trigReport = sprintf(['trigger %s, scatto singolo: ', ...
                    'agganciato'],sorgenteOra());
                return                      % record completo
            end
            if ~shown && dur > 0.2
                status(sprintf('record di %.2f s, attendo lo scatto...',dur),[0 0 0]);
                shown = true;
            end
            pause(0.02);
        end
        note = sprintf(['attenzione: lo scatto non si e'' completato entro ', ...
            '%g s (record di %.3g s).\n%s'],timeout,dur,triggerHint());
    end

    function s = triggerHint()
        % Le due cause di una lettura vuota, in ordine di frequenza.
        causes = {};

        % 1) profondita' incompatibile con la base tempi: lo strumento
        %    mostra "parameters overranges", si blocca e non acquisisce
        if ~isAutoDepth() && ~isScreenMode()
            causes{end+1} = ['Se sullo schermo dell''oscilloscopio c''e'' ', ...
                '"parameters overranges", la profondita'' scelta non e'' ', ...
                'compatibile con questa base tempi: con le tracce lunghe ', ...
                'scegli AUTO.'];
        end

        % 2) trigger
        try
            src = Osc.get_TrigSource();
            swe = Osc.get_TrigSweep();
            n = str2double(erase(upper(src),{'CHANNEL','CHAN'}));
            if startsWith(upper(src),'EXT')
                causes{end+1} = sprintf(['Il trigger e'' esterno (EXT, modo ', ...
                    '%s): la memoria richiede un impulso su EXT dopo ogni ', ...
                    'cambio di profondita''.'],swe);
            elseif ~isnan(n) && ~ismember(n,displayedChannels())
                causes{end+1} = sprintf(['Il trigger e'' su %s, che e'' spento: ', ...
                    'accendi quel canale o sposta la sorgente.'],src);
            else
                causes{end+1} = sprintf(['Nessun trigger (sorgente %s, modo ', ...
                    '%s): in NORMal serve un segnale che superi la soglia.'], ...
                    src,swe);
            end
        catch
        end

        if isempty(causes)
            s = 'Lo strumento non ha dati.';
        else
            s = strjoin(causes,newline);
        end
    end

% ---------------------------------------------------------------------
    function note = captureAccumulated(nAvg)
        % In modo AVERages la media la fa lo strumento, accumulando sui
        % trigger successivi: il manuale (2-11) dice che un numero maggiore
        % di medie "will slower the response of the displayed waveform to
        % the waveform changes". Quindi qui non si fa nessuno scatto
        % singolo, che sarebbe un solo trigger (:SINGle, 2-3) e
        % interromperebbe l'accumulo.
        %
        % Il tempo non viene atteso dallo strumento ma FISSATO in partenza
        % (vedi SCATTO_MINIMO): nAvg acquisizioni, e si ferma. Nessuna
        % interrogazione, nessun timeout, durata prevedibile.
        note = '';
        perScatto = max(recordDuration(),SCATTO_MINIMO);
        attesa    = nAvg*perScatto;

        if attesa > ATTESA_MASSIMA
            note = sprintf(['la media su %d acquisizioni chiederebbe %.0f s: ', ...
                'accumulo fermato a %g s, potrebbe non essere completa.'], ...
                nAvg,attesa,ATTESA_MASSIMA);
            attesa = ATTESA_MASSIMA;
        end

        % Qui, a differenza dello scatto singolo, lo strumento corre: se il
        % modo di sweep e' AUTO e la sorgente non fornisce impulsi, si
        % auto-scatena (2-289: "AUTO is displayed and unstable waveform is
        % displayed") e le acquisizioni mediate non sono sincronizzate fra
        % loro. Non si puo' impedire senza cambiare le impostazioni dello
        % strumento, ma si puo' GUARDARE: lo stato del trigger viene letto
        % durante l'attesa e riportato. Il tempo resta quello fissato, la
        % lettura e' solo osservazione.
        Osc.set_run();
        visti = {};
        t0 = tic;
        while toc(t0) < attesa
            status(sprintf('media su %d: accumulo, %.1f s di %.1f s...', ...
                nAvg,toc(t0),attesa),[0 0 0]);
            try
                visti{end+1} = upper(strtrim(Osc.get_TrigStatus())); %#ok<AGROW>
            catch
            end
            pause(min(0.2,attesa));
        end

        src = sorgenteOra();
        if any(strcmp(visti,'AUTO'))
            trigReport = sprintf(['trigger %s: NON agganciato (stato AUTO), ', ...
                'le acquisizioni mediate non sono sincronizzate'],src);
            note = strtrim(sprintf('%s\n%s',note,trigReport));
        elseif any(strcmp(visti,'WAIT'))
            trigReport = sprintf(['trigger %s: in attesa (stato WAIT), ', ...
                'la media puo'' essere incompleta'],src);
            note = strtrim(sprintf('%s\n%s',note,trigReport));
        elseif any(strcmp(visti,'TD'))
            trigReport = sprintf('trigger %s: agganciato (stato TD)',src);
        else
            trigReport = sprintf('trigger %s: stato non letto',src);
        end
    end

% ---------------------------------------------------------------------
    function s = sorgenteOra()
        % sorgente e modo di sweep, le due cose sono indipendenti:
        % :TRIGger:EDGe:SOURce (2-303) dice DA DOVE arriva il trigger,
        % :TRIGger:SWEep (2-289) cosa fa lo strumento se non lo trova
        try
            s = sprintf('%s/%s',Osc.get_TrigSource(),Osc.get_TrigSweep());
        catch
            s = '?';
        end
    end

    function resumeRun()
        % la memoria interna si legge solo in STOP: qui si fa ripartire
        if isempty(Osc)
            return
        end
        % Prima :RUN, poi il modo di sweep. L'ordine conta: il manuale, nella
        % pagina di :SINGle (2-3), dice che "you can use the :RUN and :STOP
        % command to set the oscilloscope to Auto trigger mode and STOP state
        % respectively", quindi un :RUN dato DOPO avrebbe rimesso AUTO,
        % cancellando l'impostazione dell'utente (per esempio NORMal, che e'
        % quella che garantisce di non acquisire senza trigger).
        if runCheck.Value
            try
                Osc.set_run();
            catch
            end
        end
        if ~isempty(sweepToRestore)
            try
                Osc.set_TrigSweep('sweep',sweepToRestore);
            catch
            end
            sweepToRestore = '';
        end
    end

% ---------------------------------------------------------------------
    function data = acquire(chans)
        screen = isScreenMode();

        if isscalar(chans)
            if screen
                data = readScreen(chans);
            else
                data = Osc.get_wavMemory('channel',chans,'method','CONT', ...
                    'format',FORMAT);
            end
            return
        end

        % Due canali dalla memoria: si ferma una volta sola e si leggono
        % entrambi, cosi' vengono dalla STESSA acquisizione.
        %
        % Dallo schermo invece NON si ferma: la traccia a schermo si legge
        % benissimo in RUN, mentre fermare subito dopo un :CLEar (serve per
        % la media) congelerebbe un display ancora vuoto e la lettura
        % tornerebbe a zero punti. Essendo il segnale agganciato al
        % trigger, i due canali letti di seguito restano coerenti.
        if ~screen
            Osc.set_stop();
            Osc.wait_TrigStatus('status','STOP','timeout',5);
        end

        cols = cell(1,numel(chans));
        for k = 1:numel(chans)
            status(sprintf('lettura CH%d...',chans(k)),[0 0 0]);
            if screen
                cols{k} = readScreen(chans(k));
            else
                cols{k} = Osc.get_wavMemory('channel',chans(k),'method','CONT', ...
                    'format',FORMAT,'stopFirst',false);
            end
        end

        n = min(cellfun(@(c) size(c,1),cols));
        if any(cellfun(@(c) size(c,1),cols) ~= n)
            warning('AcquireGUI:lengthMismatch', ...
                'I canali hanno restituito lunghezze diverse, taglio a %d punti.',n);
        end

        data = zeros(n,1+numel(chans));
        data(:,1) = cols{1}(1:n,1);
        for k = 1:numel(chans)
            data(:,k+1) = cols{k}(1:n,2);
        end
    end

    function d = readScreen(ch)
        d = Osc.get_wavScreen('channel',ch,'format',FORMAT);
        if size(d,1) >= 2
            return
        end

        % La traccia a schermo copre 14 divisioni, quindi dopo un cambio di
        % base tempi (o un :CLEar) ci vuole 14 x TimeScale perche' venga
        % ridisegnata: a 0.1 s/div sono 1.4 s. Una rilettura a tempo fisso
        % non basta, va scalata con la base tempi.
        attesa = 0.3;
        try
            attesa = min(1.2*14*Osc.get_TimeScale() + 0.2, 15);
        catch
        end
        status(sprintf('schermo non pronto, attendo %.1f s...',attesa),[0 0 0]);
        pause(attesa);
        d = Osc.get_wavScreen('channel',ch,'format',FORMAT);
    end

%% ------------------------------------------------------------- uscite

    function plotData(data,chans)
        % oltre 200000 punti il grafico e' illeggibile: si disegna un
        % sottocampionamento, file e variabile restano completi
        maxPts = 200000;
        n = size(data,1);
        if n > maxPts
            idx = round(linspace(1,n,maxPts));
            suffix = sprintf(' (%d punti, grafico decimato)',n);
        else
            idx = 1:n;
            suffix = sprintf(' (%d punti)',n);
        end
        curves = plot(ax,data(idx,1),data(idx,2:end));
        for k = 1:numel(curves)
            curves(k).Color = CHCOLOR(chans(k),:);
        end
        grid(ax,'on');
        xlabel(ax,'Tempo [s]');
        ylabel(ax,'Tensione [V]');
        title(ax,[chanText(chans),suffix]);
        xlim(ax,[data(1,1) data(end,1)]);
        if isscalar(chans)
            legend(ax,'off');
        else
            legend(ax,compose('CH%d',chans),'Location','best');
        end
    end

% ---------------------------------------------------------------------
    function vname = toWorkspace(data,base,suffix)
        base = strtrim(base);
        if isempty(base)
            base = 'data';
        end
        if ~isvarname(base)
            base = matlab.lang.makeValidName(base);
            varField.Value = base;
        end
        vname = matlab.lang.makeValidName([base,suffix]);
        assignin('base',vname,data);
    end

% ---------------------------------------------------------------------
    function writeCsv(data,full,chans)
        % Formato di get_rigol_csv, che ricostruisce i tempi come
        % t = (1:N)'*Increment + Start: percio' Start e' il tempo del
        % primo campione MENO un incremento.
        Dt = data(2,1) - data(1,1);
        tStart = data(1,1) - Dt;

        fid = fopen(full,'w');
        if fid < 0
            error('AcquireGUI:fopen','Non riesco a scrivere "%s".',full);
        end
        closeFile = onCleanup(@() fclose(fid));

        fprintf(fid,'Start(s),%d\n',tStart);
        fprintf(fid,'Increment(s),%d\n',Dt);
        fprintf(fid,'%s\n',strjoin(compose('CH%d(V)',chans),','));

        % vettorizzato: la trasposta fa scorrere fprintf per righe
        rowFmt = [repmat('%.6e,',1,numel(chans)-1),'%.6e\n'];
        fprintf(fid,rowFmt,data(:,2:end)');
    end

% ---------------------------------------------------------------------
    function writeInfo(full,csvFull,data,chans)
        % Parametri dello strumento piu' le misure selezionate.
        %
        % Non esiste un comando per sapere quali misure sono a schermo
        % (:MEASure:ITEM non c'e', e :MEASure:CLEar/:RECover non hanno
        % forma di query), e interrogare una misura la ATTIVA sul display
        % (manuale 2-210). Percio' si leggono quelle scelte nella lista, e
        % con cleanCheck si svuota prima il display in modo che a monitor
        % restino solo quelle. Lo strumento ne mostra al massimo cinque.
        % La pulizia del display NON si fa qui: vedi pulisciMisure(), che
        % viene chiamata all'inizio dello Scan. Darla a questo punto, cioe'
        % subito dopo il trasferimento dei dati, manda in stallo lo
        % strumento (misurato: dopo una lettura dello schermo non risponde
        % piu' a nessuna domanda e va riavviato).
        picked = cellstr(measList.Value);

        txt = Osc.get_setupReport('measurements',~isempty(picked), ...
            'channels',chans,'measureItems',picked);

        extra = { ''
            'ACQUISIZIONE '
            sprintf('Data: %s ',datetime('now','Format','yyyy-MM-dd HH:mm:ss'))
            sprintf('Dati: %s ',csvName(csvFull))
            sprintf('Canali letti: %s ',chanText(chans))
            sprintf('Punti: %d ',size(data,1))
            sprintf('Passo temporale(s): %.6e ',data(2,1)-data(1,1))
            sprintf('Primo campione(s): %.6e ',data(1,1))
            };

        fid = fopen(full,'w');
        if fid < 0
            error('AcquireGUI:fopen','Non riesco a scrivere "%s".',full);
        end
        closeFile = onCleanup(@() fclose(fid));

        fprintf(fid,'%s\n',txt);
        fprintf(fid,'%s\n',extra{:});
    end

%% --------------------------------------------------------------- nomi

    function full = csvPath(name,folder,suffix)
        % cartella + nome + suffisso + .csv; un nome gia' assoluto nel
        % campo File vince sulla cartella scelta
        name = strtrim(name);
        if isempty(name)
            name = 'acquisizione.csv';
        end

        [d,base,ext] = fileparts(name);
        if ~strcmpi(ext,'.csv')
            base = [base,ext];            % 'dati.v2' resta 'dati.v2'
        end
        if isempty(base)
            base = 'acquisizione';
        end
        leaf = [base,suffix,'.csv'];

        if isAbsolutePath(d)
            full = fullfile(d,leaf);
        else
            folder = strtrim(folder);
            if isempty(folder)
                folder = pwd;
            end
            full = fullfile(folder,d,leaf);
        end

        parent = fileparts(full);
        if ~isfolder(parent)
            error('AcquireGUI:noFolder','La cartella "%s" non esiste.',parent);
        end
    end

    function full = infoPath(csvFull)
        full = regexprep(csvFull,'\.csv$','.txt');
    end

    function [csvFull,infoFull,idx] = nextFreePair(name,folder,idx)
        % primo indice libero per la coppia csv+txt, cosi' i due file di
        % una scansione restano abbinati e non sovrascrivono i precedenti
        csvFull  = csvPath(name,folder,sprintf('_%d',idx));
        infoFull = infoPath(csvFull);
        while isfile(csvFull) || isfile(infoFull)
            idx = idx + 1;
            csvFull  = csvPath(name,folder,sprintf('_%d',idx));
            infoFull = infoPath(csvFull);
        end
    end

    function browseFolder()
        start = strtrim(folderField.Value);
        if isempty(start) || ~isfolder(start)
            start = pwd;
        end
        chosen = uigetdir(start,'Cartella dove salvare il CSV');
        if ischar(chosen) && isfolder(chosen)      % 0 se annulli
            folderField.Value = chosen;
        end
        try
            figure(fig);
        catch
        end
    end

%% ------------------------------------------------------------ servizio

    function setControls(state)
        for c = [depthDrop runCheck folderField browseBtn fileField ...
                 saveCheck infoCheck numCheck varField wsCheck scanBtn]
            c.Enable = state;
        end
        refreshNumField();
        refreshMeasCheck();
        refreshMeasHint();
    end

    function refreshMeasCheck()
        if strcmp(scanBtn.Enable,'on') && infoCheck.Value
            state = 'on';
        else
            state = 'off';
        end
        measList.Enable = state;
        allBtn.Enable = state;
        noneBtn.Enable = state;
        cleanCheck.Enable = state;
    end

    function refreshMeasHint()
        % lo strumento tiene a monitor solo gli ultimi cinque elementi
        n = numel(cellstr(measList.Value));
        txt = sprintf('...con queste misure (%d scelte, ctrl+clic):',n);
        if n > 5
            txt = sprintf('%s a monitor ne restano 5',txt);
        end
        measLabel.Text = txt;
    end

    function refreshNumField()
        if strcmp(scanBtn.Enable,'on') && numCheck.Value
            numField.Enable = 'on';
        else
            numField.Enable = 'off';
        end
    end

    function tf = isAbsolutePath(p)
        tf = ~isempty(p) && ~isempty(regexp(p,'^([A-Za-z]:[\\/]|\\\\|/)','once'));
    end

    function alert(message,title)
        % niente finestra modale a GUI nascosta: il messaggio resta in
        % barra di stato, cosi' i test automatici non si bloccano
        if strcmp(fig.Visible,'on')
            uialert(fig,message,title);
        end
    end

    function status(text,color)
        statusLabel.Text = text;
        statusLabel.FontColor = color;
        drawnow limitrate;
    end

    function closeInstrument()
        if ~isempty(Osc)
            try
                delete(Osc.con);
            catch
            end
            Osc = [];
        end
    end

    function onClose()
        closeInstrument();
        delete(fig);
    end
end

%% -------------------------------------------------------------- utility

function s = chanText(chans)
s = strjoin(compose('CH%d',chans),'+');
end

function s = csvName(p)
if isempty(p)
    s = '(non salvato)';
else
    [~,b,e] = fileparts(p);
    s = [b,e];
end
end

function s = srateText(srate)
if isnan(srate) || srate <= 0
    s = '';
else
    s = sprintf(', %.3g Sa/s',srate);
end
end

function closeDialog(dlg)
if ~isempty(dlg) && isvalid(dlg)
    close(dlg);
end
end
